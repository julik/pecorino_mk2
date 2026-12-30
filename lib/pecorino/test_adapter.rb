# frozen_string_literal: true

require_relative "adapters/base_adapter"

# Keeps the throttles in memory, and allows the time to be controlled from tests. It follows `travel_to` and `freeze_time` from Rails,
# Timecop and anything else which replaces `Time.now`. On top of that it has its own controls, for when only the throttles should
# experience the passage of time.
#
# When nothing replaces `Time.now` the wall clock is ignored, so leap seconds and NTP corrections do not affect your tests.
#
# You normally get it from `test_pecorino` in your tests, see {Pecorino::TestHelper}
class Pecorino::TestAdapter < Pecorino::Adapters::BaseAdapter
  SECOND = 1_000_000_000
  CLOCK_RESOLUTION = 1_000 # On macOS, other platforms are more precise
  CLOCK_SLACK = 10_000
  MAX_CLOCK_READ_DURATION = 1_000_000
  # Timecop and mocking libraries replace the singleton method, this one always gives us the actual clock
  CLOCK_GETTIME = Process.instance_method(:clock_gettime)
  private_constant :SECOND, :CLOCK_RESOLUTION, :CLOCK_SLACK, :MAX_CLOCK_READ_DURATION, :CLOCK_GETTIME

  # @api private
  Event = Struct.new(:number, :type, :key, :n_tokens, :barely, :level, :filled)
  # The `steady_level` only leaks when the test moves the time, and not because the test takes time
  Bucket = Struct.new(:number, :level, :time, :empty_at, :steady_level, :travelled)
  private_constant :Bucket

  # What `fill!` and `drain!` have decided about the throttles. While it is closed there is no bucket involved, and so nothing can leak.
  class Latch
    attr_reader :number, :subject

    def initialize(number, subject, leaving: 0, refusals: nil, open: false)
      @number = number
      @subject = subject
      @leaving = leaving
      @refusals = refusals
      @open = open
      @taken = Hash.new(0)
      @refused = Hash.new(0)
      @drained = {}
    end

    def fill?
      !@open
    end

    def closed?(key)
      fill? && !used_up?(key)
    end

    def used_up?(key)
      !!@refusals && @refused[key] >= @refusals
    end

    # True just the first time it gets asked once the refusals are used up
    def drain_once?(key)
      used_up?(key) && !@drained[key] && @drained[key] = true
    end

    def limits_refusals?
      !!@refusals
    end

    def room(key, capacity)
      [[@leaving, capacity].min - @taken[key], 0].max
    end

    def take(key, n_tokens, capacity)
      @taken[key] = (@taken[key] + n_tokens).clamp(0, [@leaving, capacity].min)
    end

    def refuse(key)
      @refused[key] += 1
    end
  end
  private_constant :Latch

  def initialize
    @mutex = Mutex.new # System tests run the application in a separate thread
    @offset = 0
    @frozen_at = nil
    @buckets = {}
    @blocks = {}
    @latches = []
    @limits = {} # Capacity and leak rate, since only the caller knows them
    @events = []
    @last_event_number = 0
    @moved_by = @ahead_by = 0 # What the test has done to Time.now, and what that means for the throttles
    @travelled = 0 # How far the test has moved the time, without the time that has passed by itself
    follow_time
  end

  # Removes all leaky buckets and blocks, and forgets what has happened so far
  #
  # @return [void]
  def clear!
    @mutex.synchronize do
      @buckets.clear
      @blocks.clear
      @latches.clear
      @events.clear
      @cache_namespace = nil
    end
  end

  # Makes throttles refuse requests until you call `drain!`. Nothing else will make them accept a request: not the time your test takes,
  # not moving the time, and not a refund. This also applies to throttles which only get used later on, so there is no need to know
  # what they are.
  #
  # @example
  #   test_pecorino.fill!
  #   test_pecorino.fill!(key: /login/, leaving: 1)
  #   test_pecorino.fill!(key: "api", refusals: 2) # The 3rd attempt succeeds
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottle, Pecorino::TestThrottles, nil] which
  #   throttles to fill. If omitted it will be all of them.
  # @param leaving[Numeric] how many tokens should still fit
  # @param refusals[Integer, nil] drain a throttle once it has refused this many times. Finding it blocked or full counts as well.
  # @yield if a block is given the throttles get drained at the end of it
  # @return [Object] the return value of the block
  def fill!(key: nil, leaving: 0, refusals: nil)
    raise ArgumentError, "leaving: must not be negative" if leaving.negative?
    raise ArgumentError, "refusals: must be a positive Integer" if refusals && !(refusals.is_a?(Integer) && refusals.positive?)
    subject = Pecorino::TestAssertions::Subject.new(self, key)
    @mutex.synchronize do
      @latches << Latch.new(next_number, subject, leaving: leaving, refusals: refusals)
      @cache_namespace = nil
    end
    return unless block_given?
    begin
      yield
    ensure
      drain!(key: key)
    end
  end

  # Empties throttles and lifts their blocks, so that they accept requests again. From then on they behave like they do in production.
  #
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottle, Pecorino::TestThrottles, nil] which
  #   throttles to drain. If omitted it will be all of them.
  # @return [void]
  def drain!(key: nil)
    subject = Pecorino::TestAssertions::Subject.new(self, key)
    @mutex.synchronize do
      @latches << Latch.new(next_number, subject, open: true)
      (@buckets.keys | @blocks.keys).each { |used_key| empty(used_key) if subject.match?(used_key) }
      @cache_namespace = nil
    end
    nil
  end

  # Returns the throttles which got used, including those which only got checked with `able_to_accept?`
  #
  # @example
  #   janes = test_pecorino.throttles_touched { login_as "jane" }
  #   bobs = test_pecorino.throttles_touched { login_as "bob" }
  #   assert_empty janes & bobs
  # @param key[String, Regexp, Pecorino::Throttle, nil] only return the throttles which match
  # @yield if a block is given only the throttles used in the block, otherwise it is all of them since the test started
  # @return [Pecorino::TestThrottles]
  def throttles_touched(key: nil)
    subject = Pecorino::TestAssertions::Subject.new(self, key)
    last_number = last_event_number if block_given?
    yield if block_given?
    keys = events(after: last_number || 0).map(&:key).uniq.select { |touched_key| subject.match?(touched_key) }
    Pecorino::TestThrottles.new(keys.map { |touched_key| Pecorino::TestThrottle.new(self, touched_key) })
  end

  # Stops the time for the throttles, `Time.now` is not affected. Until `unfreeze_time!` gets called only `travel!` can move it.
  #
  # @return [void]
  def freeze_time!
    @mutex.synchronize { @frozen_at ||= follow_time }
  end

  # Makes the throttles follow `Time.now` again, including the time that has passed while they were frozen
  #
  # @return [void]
  def unfreeze_time!
    @mutex.synchronize do
      @frozen_at = nil
      @cache_namespace = nil
    end
  end

  # Moves the time for the throttles, `Time.now` is not affected
  #
  # @param duration[#to_f] by how many seconds to move. Can be negative.
  # @return [void]
  def travel!(duration)
    @mutex.synchronize do
      @offset += nanoseconds(duration)
      @cache_namespace = nil
    end
  end

  def state(key:, capacity:, leak_rate:)
    @mutex.synchronize do
      if (latch = latch_for(key))
        @limits[key.to_s] = [capacity, leak_rate]
        room = latch.room(key.to_s, capacity)
        latch.refuse(key.to_s) if room.zero?
        level_and_full(capacity - room, capacity)
      else
        level_and_full(level_after_leak(key, capacity, leak_rate, now), capacity)
      end.tap { |_level, full| record(:checked, key).last.filled = full }
    end
  end

  def add_tokens(key:, capacity:, leak_rate:, n_tokens:)
    @mutex.synchronize do
      if (latch = latch_for(key))
        @limits[key.to_s] = [capacity, leak_rate]
        room = latch.room(key.to_s, capacity)
        latch.take(key.to_s, n_tokens, capacity)
        record_fillup(key, n_tokens)
        record(:overflowed, key) if tidy(n_tokens) > tidy(room)
        next level_and_full(capacity - latch.room(key.to_s, capacity), capacity)
      end

      t = now
      level = (level_after_leak(key, capacity, leak_rate, t) + n_tokens).clamp(0.0, capacity.to_f)
      steady_level = steady_level(key)
      store_level(key, level, leak_rate, t, steady_level + n_tokens)
      record_fillup(key, n_tokens)
      record(:overflowed, key) if tidy(steady_level + n_tokens) > tidy(capacity)
      level_and_full(level, capacity)
    end
  end

  def add_tokens_conditionally(key:, capacity:, leak_rate:, n_tokens:)
    @mutex.synchronize do
      if (latch = latch_for(key))
        @limits[key.to_s] = [capacity, leak_rate]
        room = latch.room(key.to_s, capacity)
        accepted = !n_tokens.positive? || tidy(n_tokens) <= tidy(room)
        if accepted
          latch.take(key.to_s, n_tokens, capacity)
          record_fillup(key, n_tokens)
        else
          latch.refuse(key.to_s)
          record(:refused, key, n_tokens)
        end
        next [*level_and_full(capacity - latch.room(key.to_s, capacity), capacity), accepted]
      end

      t = now
      level_before = level_after_leak(key, capacity, leak_rate, t)
      level = [level_before + n_tokens, 0.0].max
      if tidy(level) > tidy(capacity)
        record(:refused, key, n_tokens)
        return [*level_and_full(level_before, capacity), false]
      end

      store_level(key, level, leak_rate, t, steady_level(key) + n_tokens)
      record_fillup(key, n_tokens)
      [*level_and_full(level, capacity), true]
    end
  end

  def set_block(key:, block_for:)
    raise ArgumentError, "block_for must be positive" unless block_for > 0
    @mutex.synchronize do
      set_at = monotonic_time # Before `now`, so that being suspended in between can't make the block look shorter
      @blocks[key.to_s] = [now + nanoseconds(block_for), set_at]
      record(:block_set, key)
    end
    Time.now + block_for.to_f
  end

  # The callers compare the result with `Time.now`, so it has to be relative to that and not to our own clock
  def blocked_until(key:)
    remaining = @mutex.synchronize do
      latch = latch_for(key)
      t = now
      blocked_until, _ = @blocks.fetch(key.to_s, t)
      latch&.refuse(key.to_s) if blocked_until > t
      (blocked_until - t).tap { |remaining| record(remaining.positive? ? :blocked : :checked, key, barely: remaining < SECOND && Time.now.nsec.zero?) }
    end
    Time.now + Rational(remaining, SECOND) if remaining.positive?
  end

  def prune
    @mutex.synchronize do
      t = now
      @blocks.delete_if { |_key, (blocked_until, _set_at)| blocked_until < t }
      @buckets.delete_if { |key, bucket| bucket.empty_at < t && steady_level(key).zero? }
    end
  end

  # Changes whenever a block may have been lifted without `Time.now` changing, see {Pecorino::CachedThrottle}
  #
  # @api private
  def cache_namespace
    # Test frameworks call `srand` with the same seed over and over, so the global generator would repeat itself
    @mutex.synchronize do
      # A refusal served from the cache could not be counted
      @cache_namespace = nil if @latches.any?(&:limits_refusals?)
      @cache_namespace ||= Random.new.seed.to_s(36)
    end
  end

  # @api private
  def events(after: 0)
    @mutex.synchronize { @events.select { |event| event.number > after } }
  end

  # What was meant to be filled, but did not get used afterwards
  #
  # @api private
  def unused_fills
    @mutex.synchronize do
      @latches.select(&:fill?).reject { |fill| @events.any? { |event| event.number > fill.number && fill.subject.match?(event.key) } }.map(&:subject)
    end
  end

  # @api private
  def filled?(key)
    @mutex.synchronize { !!closed_latch(key) }
  end

  # @api private
  def last_event_number
    @mutex.synchronize { @last_event_number }
  end

  # @api private
  def capacity_of(key)
    @mutex.synchronize { @limits[key]&.first }
  end

  # @api private
  def level_of(key)
    @mutex.synchronize do
      now # To notice if the time was moved
      steady_level(key) if @limits.key?(key)
    end
  end

  # @api private
  def with_stopped_time
    already_stopped = @mutex.synchronize { @frozen_at }
    freeze_time!
    yield
  ensure
    unfreeze_time! unless already_stopped
  end

  # Returns the remaining duration of every block in effect. This is a range from what remains now to what would have remained
  # if the test took no time since the block was set.
  #
  # @api private
  def remaining_blocks
    @mutex.synchronize do
      t = now
      @blocks.select { |_key, (blocked_until, _set_at)| blocked_until > t }.transform_values do |(blocked_until, set_at)|
        (blocked_until - t).fdiv(SECOND)..(blocked_until - t + monotonic_time - set_at).fdiv(SECOND)
      end
    end
  end

  # @api private
  def self.key_of(throttle_or_key)
    (throttle_or_key.respond_to?(:key) ? throttle_or_key.key : throttle_or_key).to_s
  end

  private

  def record(type, key, n_tokens = nil, barely: false)
    @events << Event.new(next_number, type, key.to_s, n_tokens, barely)
  end

  def record_fillup(key, n_tokens)
    return record(:checked, key, n_tokens) unless n_tokens.positive?
    event = record(:accepted, key, n_tokens).last
    event.level = steady_level(key)
    event.filled = event.level >= tidy(@limits.fetch(key.to_s).first)
  end

  def next_number
    @last_event_number += 1
  end

  def monotonic_time
    read_clock(Process::CLOCK_MONOTONIC)
  end

  def now
    (@frozen_at || follow_time) + @offset
  end

  # Only up to date after calling `now`
  def travelled
    @travelled + @offset
  end

  # Returns the monotonic time, moved by as much as `Time.now` has been moved in the test. Real changes of the wall clock affect
  # both `Time.now` and CLOCK_REALTIME, so the difference between the two is what the test has done.
  def follow_time
    wall, real_before, real_after, monotonic = read_clocks
    return @last_time if wall == @last_wall # Frozen, and has to stay so even if the real clock changes

    was_frozen = @frozen
    @frozen = frozen_at?(wall)
    moved_by = (wall - real_after - CLOCK_SLACK)..(wall - real_before + CLOCK_SLACK)
    if !@frozen && moved_by.cover?(0)
      @moved_by = @ahead_by = @travelled = 0
      time = monotonic
    elsif !@frozen && moved_by.cover?(@moved_by)
      # Moved but still ticking, like with Timecop.travel. Measuring the difference anew every time would make our time jitter
      time = monotonic + @ahead_by
    else
      moved_by = wall - ((real_before + real_after) / 2)
      time = if was_frozen
        # The new time is based on the frozen one, which knows nothing of what the real clock did in the meantime
        @travelled += wall - @last_wall
        @last_time + (wall - @last_wall)
      else
        jump = moved_by - @moved_by
        @travelled += jump unless (-lost_precision(wall)..CLOCK_SLACK).cover?(jump) # Just freezing the time is not travelling
        restore_precision(wall, monotonic + @ahead_by + jump)
      end
      @moved_by = moved_by
      @ahead_by = time - monotonic
    end

    @last_wall = wall
    @last_time = time
  end

  # Rails cuts off the fraction of the second, so freezing would send us back in time
  def restore_precision(wall, time)
    (@last_time && (time...(time + lost_precision(wall))).cover?(@last_time)) ? @last_time : time
  end

  def lost_precision(wall)
    (wall % SECOND).zero? ? SECOND : (CLOCK_SLACK * 10)
  end

  def frozen_at?(wall)
    started_at = read_clock(Process::CLOCK_MONOTONIC)
    loop do
      return false if wall_time != wall
      return true if read_clock(Process::CLOCK_MONOTONIC) - started_at > CLOCK_RESOLUTION * 2
    end
  end

  # The clock may get changed, or the thread suspended, in between the reads. The difference would then look like time travel.
  def read_clocks
    reading = nil
    10.times do
      monotonic_before = read_clock(Process::CLOCK_MONOTONIC)
      real_before = read_clock(Process::CLOCK_REALTIME)
      wall = wall_time
      real_after = read_clock(Process::CLOCK_REALTIME)
      monotonic_after = read_clock(Process::CLOCK_MONOTONIC)

      reading = [wall, real_before, real_after, (monotonic_before + monotonic_after) / 2]
      duration = monotonic_after - monotonic_before
      break if duration < MAX_CLOCK_READ_DURATION && (real_after - real_before - duration).abs < CLOCK_SLACK
    end
    reading
  end

  def wall_time
    time = Time.now
    time.to_i * SECOND + time.nsec
  end

  def read_clock(clock_id)
    CLOCK_GETTIME.bind_call(Process, clock_id, :nanosecond)
  end

  def nanoseconds(duration)
    (duration.to_f * SECOND).round
  end

  def level_after_leak(key, capacity, leak_rate, t)
    @limits[key.to_s] = [capacity, leak_rate]
    bucket = @buckets[key.to_s]
    bucket ? leak(bucket.level, t - bucket.time, leak_rate) : 0.0
  end

  # Needs the limits, so they have to be stored first
  def steady_level(key)
    capacity, leak_rate = @limits.fetch(key.to_s)
    bucket = @buckets[key.to_s]
    if (latch = closed_latch(key))
      tidy(capacity - latch.room(key.to_s, capacity))
    elsif bucket
      leak(bucket.steady_level, travelled - bucket.travelled, leak_rate)
    else
      0.0
    end
  end

  # To be used when the application uses the throttle. The block gets set after the last refusal was counted, so the throttle can only be
  # drained once it gets used again.
  def latch_for(key)
    latch = last_latch(key)
    empty(key) if latch&.drain_once?(key.to_s)
    closed_latch(key)
  end

  def closed_latch(key)
    latch = last_latch(key)
    latch if latch&.closed?(key.to_s)
  end

  # The most recent `fill!` or `drain!` wins
  def last_latch(key)
    @latches.reverse_each.find { |latch| latch.subject.match?(key.to_s) }
  end

  def empty(key)
    @buckets.delete(key.to_s)
    @blocks.delete(key.to_s)
  end

  def leak(level, elapsed, leak_rate)
    elapsed = [elapsed, 0].max # Time may go backwards, and the bucket must not fill up from that
    tidy([level - (elapsed.fdiv(SECOND) * leak_rate), 0.0].max)
  end

  def store_level(key, level, leak_rate, t, steady_level)
    capacity, _ = @limits.fetch(key.to_s)
    steady_level = tidy(steady_level.clamp(0.0, capacity.to_f))
    @buckets[key.to_s] = Bucket.new(next_number, tidy(level), t, t + nanoseconds(level / leak_rate), steady_level, travelled)
  end

  def level_and_full(level, capacity)
    full = tidy(level) >= tidy(capacity)
    [full ? [level, capacity.to_f].max : tidy(level), full]
  end

  # 10 tokens leaking for exactly 60 seconds at 10/60 per second may leave 1e-15 of a token, which is enough to refuse a request
  def tidy(level)
    level.to_f.round(9)
  end
end
