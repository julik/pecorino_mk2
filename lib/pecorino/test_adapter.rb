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
  Event = Struct.new(:number, :type, :key, :n_tokens)

  def initialize
    @mutex = Mutex.new # System tests run the application in a separate thread
    @offset = 0
    @frozen_at = nil
    @buckets = {}
    @blocks = {}
    @events = []
    @last_event_number = 0
    @moved_by = @ahead_by = 0 # What the test has done to Time.now, and what that means for the throttles
    follow_time
  end

  # Removes all leaky buckets and blocks, and forgets the increments made so far
  #
  # @return [void]
  def clear!
    @mutex.synchronize do
      @buckets.clear
      @blocks.clear
      @events.clear
      @cache_namespace = nil
    end
  end

  # Fills the throttle to capacity, so that it will refuse the next request and become blocked. It only leaks when you move the time,
  # and not because the test takes long.
  #
  # @param key[#to_s, Pecorino::Throttle, Pecorino::LeakyBucket] the throttle to fill, or its key
  # @return [void]
  def fill!(key:)
    @mutex.synchronize do
      # Has to be read first, so that a delay between the two does not look like the test moving the time
      filled_at = monotonic_time
      # We learn the capacity from the next request
      @buckets[self.class.key_of(key)] = [Float::INFINITY, now, Float::INFINITY, filled_at]
    end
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
      level_and_full(level_after_leak(key, capacity, leak_rate, now), capacity)
    end
  end

  def add_tokens(key:, capacity:, leak_rate:, n_tokens:)
    @mutex.synchronize do
      t = now
      level = (level_after_leak(key, capacity, leak_rate, t) + n_tokens).clamp(0.0, capacity.to_f)
      store_level(key, level, leak_rate, t)
      record(:accepted, key, n_tokens) if n_tokens.positive?
      level_and_full(level, capacity)
    end
  end

  def add_tokens_conditionally(key:, capacity:, leak_rate:, n_tokens:)
    @mutex.synchronize do
      t = now
      level_before = level_after_leak(key, capacity, leak_rate, t)
      level = [level_before + n_tokens, 0.0].max
      if tidy(level) > tidy(capacity)
        record(:refused, key, n_tokens)
        return [*level_and_full(level_before, capacity), false]
      end

      store_level(key, level, leak_rate, t)
      record(:accepted, key, n_tokens) if n_tokens.positive?
      [*level_and_full(level, capacity), true]
    end
  end

  def set_block(key:, block_for:)
    raise ArgumentError, "block_for must be positive" unless block_for > 0
    @mutex.synchronize do
      set_at = monotonic_time # Before `now`, same as in `fill!`
      @blocks[key.to_s] = [now + nanoseconds(block_for), set_at]
    end
    Time.now + block_for.to_f
  end

  # The callers compare the result with `Time.now`, so it has to be relative to that and not to our own clock
  def blocked_until(key:)
    remaining = @mutex.synchronize do
      t = now
      blocked_until, _ = @blocks.fetch(key.to_s, t)
      (blocked_until - t).tap { |remaining| record(:blocked, key) if remaining.positive? }
    end
    Time.now + Rational(remaining, SECOND) if remaining.positive?
  end

  def prune
    @mutex.synchronize do
      t = now
      @blocks.delete_if { |_key, (blocked_until, _set_at)| blocked_until < t }
      @buckets.delete_if { |_key, (_level, _last_touched_at, empty_at)| empty_at < t }
    end
  end

  # Changes whenever a block may have been lifted without `Time.now` changing, see {Pecorino::CachedThrottle}
  #
  # @api private
  def cache_namespace
    # Test frameworks call `srand` with the same seed over and over, so the global generator would repeat itself
    @mutex.synchronize { @cache_namespace ||= Random.new.seed.to_s(36) }
  end

  # @api private
  def events(after: 0)
    @mutex.synchronize { @events.select { |event| event.number > after } }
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

  def record(type, key, n_tokens = nil)
    @events << Event.new(@last_event_number += 1, type, key.to_s, n_tokens)
  end

  def monotonic_time
    read_clock(Process::CLOCK_MONOTONIC)
  end

  def now
    (@frozen_at || follow_time) + @offset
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
      @moved_by = @ahead_by = 0
      time = monotonic
    elsif !@frozen && moved_by.cover?(@moved_by)
      # Moved but still ticking, like with Timecop.travel. Measuring the difference anew every time would make our time jitter
      time = monotonic + @ahead_by
    else
      moved_by = wall - ((real_before + real_after) / 2)
      time = if was_frozen
        # The new time is based on the frozen one, which knows nothing of what the real clock did in the meantime
        @last_time + (wall - @last_wall)
      else
        restore_precision(wall, monotonic + @ahead_by + (moved_by - @moved_by))
      end
      @moved_by = moved_by
      @ahead_by = time - monotonic
    end

    @last_wall = wall
    @last_time = time
  end

  # Rails cuts off the fraction of the second, so freezing would send us back in time
  def restore_precision(wall, time)
    lost_precision = (wall % SECOND).zero? ? SECOND : (CLOCK_SLACK * 10)
    (@last_time && (time...(time + lost_precision)).cover?(@last_time)) ? @last_time : time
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
    level, last_touched_at, _empty_at, filled_at = @buckets.fetch(key.to_s) { return 0.0 }
    elapsed = [t - last_touched_at, 0].max # Time may go backwards, and the bucket must not fill up from that
    if filled_at # Using `fill!`
      level = capacity
      elapsed = 0 if elapsed <= monotonic_time - filled_at + CLOCK_SLACK
    end
    tidy([level - (elapsed.fdiv(SECOND) * leak_rate), 0.0].max)
  end

  def store_level(key, level, leak_rate, t)
    @buckets[key.to_s] = [tidy(level), t, t + nanoseconds(level / leak_rate)]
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
