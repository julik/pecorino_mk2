# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/fake_clocks"
require "active_support/testing/time_helpers"

# None of these sleep, and none use the actual clocks. That way they can put leap seconds where they hurt.
class TestAdapterClockTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::TimeHelpers

  class AdapterWithFakeClocks < Pecorino::TestAdapter
    def initialize(clocks)
      @clocks = clocks
      super()
    end

    private

    def read_clock(clock_id) = @clocks.read(clock_id)
  end

  STEPS = {
    "a positive leap second" => -1, "a negative leap second" => 1,
    "a small NTP correction" => -0.05, "losing an hour" => -3600, "gaining an hour" => 3600,
    "resuming a virtual machine" => 3 * 86400, "a wall clock starting at 1970" => -1_483_228_798
  }

  setup do
    use_clocks(FakeClocks.new)
  end

  teardown do
    Timecop.return
    Timecop.mock_process_clock = false
    travel_back
    @clocks.uninstall
  end

  def use_clocks(clocks)
    @clocks&.uninstall
    @clocks = clocks.tap(&:install)
    @adapter = AdapterWithFakeClocks.new(@clocks)
  end

  def bucket(key: "bucket", capacity: 100, leak_rate: 1)
    Pecorino::LeakyBucket.new(key: key, capacity: capacity, leak_rate: leak_rate, adapter: @adapter)
  end

  def throttle(key: "throttle", capacity: 5, over_time: 60, block_for: 60)
    Pecorino::Throttle.new(key: key, capacity: capacity, over_time: over_time, block_for: block_for, adapter: @adapter)
  end

  def block!(block_for)
    Pecorino::Block.set!(key: "throttle", block_for: block_for, adapter: @adapter)
  end

  def blocked?
    !!Pecorino::Block.blocked_until(key: "throttle", adapter: @adapter)
  end

  def count_accepted(throttle, n_requests)
    n_requests.times.count { !throttle.request.blocked? }
  end

  STEPS.each do |name, seconds|
    test "#{name} between fillups neither leaks nor retains tokens" do
      bucket.fillup(50)
      @clocks.pass(5)
      @clocks.step(seconds)
      @clocks.pass(5)
      assert_in_delta 41, bucket.fillup(1).level, 0.001
    end

    test "#{name} does not change how many requests get accepted" do
      requests = throttle
      accepted = 10.times.count do |n|
        @clocks.step(seconds) if n == 3
        !requests.request.blocked?
      end
      assert_equal 5, accepted
    end

    test "#{name} neither lifts nor extends a block" do
      block!(60)
      @clocks.pass(30)
      @clocks.step(seconds)
      @clocks.pass(29.9)
      assert blocked?
      assert_in_delta 0.1, Pecorino::Block.blocked_until(key: "throttle", adapter: @adapter) - Time.now, 0.001
      @clocks.pass(0.2)
      refute blocked?
    end

    test "#{name} does not move a frozen time" do
      [-> { freeze_time }, -> { Timecop.freeze }, -> { travel_to(3.days.from_now) }, -> { Timecop.freeze(Time.utc(1999)) }].each do |freeze|
        use_clocks(FakeClocks.new)
        freeze.call
        block!(60)
        bucket.fillup(50)
        @clocks.pass(3)
        @clocks.step(seconds)
        assert_equal 50, bucket.state.level
        assert_equal Time.now + 60, Pecorino::Block.blocked_until(key: "throttle", adapter: @adapter)

        travel_back
        Timecop.return
      ensure
        travel_back
        Timecop.return
      end
    end

    test "#{name} while frozen does not affect a relative travel" do
      freeze_time
      block!(60)
      bucket.fillup(50)
      @clocks.step(seconds)
      travel(59)
      assert blocked?
      travel(1)
      refute blocked?
      assert_equal 0, bucket.state.level
    end

    test "#{name} after Timecop.travel does not matter" do
      bucket.fillup(50)
      Timecop.travel(Time.now + 20)
      assert_in_delta 30, bucket.state.level, 0.001
      @clocks.step(seconds)
      @clocks.pass(5)
      assert_in_delta 25, bucket.state.level, 0.001
      Timecop.return
      assert_in_delta 45, bucket.state.level, 0.001
    end

    test "#{name} at any point between reading the clocks is harmless" do
      situations = {
        "real" => [-> {}, 50], "frozen by Rails" => [-> { freeze_time }, 50], "frozen by Timecop" => [-> { Timecop.freeze }, 50],
        "travelled" => [-> { Timecop.travel(Time.now + 20) }, 30]
      }
      situations.each do |situation, (change_time, expected_level)|
        1.upto(60) do |n_reads|
          use_clocks(FakeClocks.new)
          bucket.fillup(50)
          block!(60)
          change_time.call
          2.times { bucket.state }
          @clocks.after_reads(n_reads) { @clocks.step(seconds) }
          10.times { assert_in_delta expected_level, bucket.state.level, 0.001, "#{situation}, after #{n_reads} reads" }
        ensure
          travel_back
          Timecop.return
        end
      end
    end
  end

  test "a smeared leap second does not matter" do
    bucket(leak_rate: 0.001).fillup(50)
    block!(86400)
    86.times { @clocks.pass(1000, smear: -1 / 86400r) }
    assert_in_delta 0, bucket(leak_rate: 0.001).state.level, 0.001
    assert blocked?
    @clocks.pass(401)
    refute blocked?
  end

  test "being suspended between reading the clocks does not look like time travel" do
    1.upto(60) do |n_reads|
      use_clocks(FakeClocks.new)
      bucket.fillup(50)
      Timecop.travel(Time.now + 20)
      2.times { bucket.state }
      @clocks.after_reads(n_reads) { @clocks.pass(2) }
      15.times { bucket.state }
      assert_in_delta 28, bucket.state.level, 0.001, "After #{n_reads} reads"
      Timecop.return
    end
  end

  test "being suspended during fill! and set_block does not count as time travel" do
    1.upto(40) do |n_reads|
      use_clocks(FakeClocks.new)
      @clocks.after_reads(n_reads) { @clocks.pass(5) }
      @adapter.fill!(key: "bucket")
      block!(60)
      assert_predicate bucket.state, :full?, "After #{n_reads} reads"
      assert_operator @adapter.remaining_blocks.fetch("throttle").end, :>=, 60, "After #{n_reads} reads"
      10.times { bucket.state }
      assert_predicate bucket.state, :full?, "After #{n_reads} reads"
    end
  end

  test "time does not run backwards while travelled, however long reading the clocks takes" do
    random = Random.new(42)
    Timecop.travel(Time.now + 100)
    times = 500.times.map do
      @clocks.after_reads(random.rand(1..5)) { @clocks.pass(random.rand(0..0.0005)) }
      @adapter.send(:now)
    end
    assert_equal times.sort, times
  end

  test "works with the process clock mocked by Timecop" do
    Timecop.mock_process_clock = true
    bucket.fillup(50)
    Timecop.travel(Time.now + 20) { assert_in_delta 30, bucket.state.level, 0.001 }
    Timecop.freeze(Time.now + 20) do
      assert_in_delta 30, level = bucket.state.level, 0.001
      @clocks.pass(5)
      assert_equal level, bucket.state.level
    end
  end

  test "the actual clocks can be read when Timecop is mocking them" do
    Timecop.mock_process_clock = true
    Timecop.freeze(Time.at(0)) do
      assert_operator Pecorino::TestAdapter.new.send(:read_clock, Process::CLOCK_REALTIME), :>, Time.utc(2025).to_i * 1_000_000_000
    end
  end

  test "works with a test replacing Time.now itself" do
    bucket.fillup(50)
    start = Time.now
    original = Time.method(:now)
    [[start, 50], [start + 10, 40], [start + 20, 30], [start - 100, 50]].each do |time, expected_level|
      Time.define_singleton_method(:now) { time }
      @clocks.pass(3)
      assert_in_delta expected_level, bucket.state.level, 0.001
    end
  ensure
    Time.define_singleton_method(:now, original)
  end

  test "accepts exactly the capacity when frozen, however fast it leaks and long it takes" do
    [-> { freeze_time }, -> { Timecop.freeze }, -> { @adapter.freeze_time! }].each do |freeze|
      freeze.call
      [1, 3, 7, 10, 100].product([0.01, 1, 60, 3600]).each do |capacity, over_time|
        requests = throttle(key: "#{freeze.object_id}-#{capacity}-#{over_time}", capacity: capacity, over_time: over_time)
        accepted = (capacity + 3).times.count do
          @clocks.pass(0.3)
          !requests.request.blocked?
        end
        assert_equal capacity, accepted
      end
      travel_back
      Timecop.return
    end
  end

  test "has room for exactly the capacity again after exactly over_time" do
    freeze_time
    1.upto(60).to_a.product([1, 7, 60, 3600, 86400]).each do |capacity, over_time|
      full = bucket(key: "#{capacity}-#{over_time}", capacity: capacity, leak_rate: capacity / over_time.to_f)
      assert_predicate full.fillup_conditionally(capacity), :accepted?
      refute_predicate full.fillup_conditionally(1), :accepted?

      travel(over_time)
      assert_equal 0, full.state.level
      result = full.fillup_conditionally(capacity)
      assert_predicate result, :accepted?, "Capacity #{capacity} over #{over_time}"
      assert_predicate result, :full?
    end
  end

  test "lifts a block after exactly block_for and not any earlier, if frozen first" do
    [0, 0.0000001, 0.5, 0.7, 0.9999999].each do |fraction|
      use_clocks(FakeClocks.new(wall: Time.utc(2025) + fraction))
      block!(60)
      freeze_time # Cuts off the fraction, and the block is there already
      assert blocked?
      travel(59)
      assert blocked?
      travel(1)
      refute blocked?, "Set at a fraction of #{fraction}"
      travel_back
    end
  end

  test "freezing does not lose or gain a fraction of a second" do
    [-> { freeze_time }, -> { Timecop.freeze }, -> { Timecop.freeze(Time.now) }].each do |freeze|
      [1, 100, 5_000, 20_000].each do |tick|
        use_clocks(FakeClocks.new(tick: tick))
        fast = bucket(leak_rate: 100)
        fast.fillup(50)
        freeze.call
        block!(60)
        assert_in_delta 50, fast.state.level, 0.1
        Time.now.nsec.zero? ? travel(60) : Timecop.freeze(Time.now + 60)
        refute blocked?
        travel_back
        Timecop.return
        assert_in_delta 50, fast.state.level, 0.5 # Which is the time the reading took
      ensure
        travel_back
        Timecop.return
      end
    end
  end

  test "DST changes do not matter" do
    timezone_before = ENV["TZ"]
    ENV["TZ"] = "Europe/Amsterdam"
    [Time.utc(2025, 3, 30, 0, 59, 50), Time.utc(2025, 10, 26, 0, 59, 50)].each do |before_change|
      use_clocks(FakeClocks.new(wall: before_change))
      block!(60)
      bucket.fillup(50)
      @clocks.pass(20)
      assert_in_delta 30, bucket.state.level, 0.001
      travel(30) { assert blocked? }
      travel(41) { refute blocked? }
    end
  ensure
    ENV["TZ"] = timezone_before
  end

  test "far away dates and going back" do
    bucket.fillup(50)
    block!(60)
    [Time.utc(1950), Time.utc(1970), Time.utc(2016)].each do |time|
      travel_to(time) do
        assert_equal 50, bucket.state.level.round
        assert blocked?
      end
    end
    travel_to(Time.utc(9999)) do
      assert_equal 0, bucket.state.level
      refute blocked?
    end
    assert blocked?
    assert_in_delta 50, bucket.state.level, 0.001
  end

  test "retry_after does not get rounded up by a second" do
    [0, 0.3, 0.9999999].each do |fraction|
      use_clocks(FakeClocks.new(wall: Time.utc(2025) + fraction))
      freeze_time do
        throttle.request(5)
        [0, 7, 52].each do |seconds|
          travel(seconds)
          error = assert_raises(Pecorino::Throttle::Throttled) { throttle.request! }
          assert_equal({0 => 60, 7 => 53, 52 => 1}.fetch(seconds), error.retry_after)
        end
      end
    end
  end

  test "threads agree about the time while the clock is getting changed" do
    use_clocks(FakeClocks.new)
    @adapter.freeze_time!
    requests = throttle(capacity: 50)
    accepted = 8.times.map do |n|
      Thread.new do
        20.times.count do
          @clocks.step(n.odd? ? -1 : 1)
          !requests.request.blocked?
        end
      end
    end
    assert_equal 50, accepted.sum(&:value)
  end

  # The reference model has a single number for the time. What the wall clock does must not make any difference to it.
  test "behaves like a simple model during random clock changes, travels and freezes" do
    seeds = ENV["PECORINO_CLOCK_SEED"] ? [ENV["PECORINO_CLOCK_SEED"].to_i] : Array.new(100) { Random.new_seed % 1_000_000_000 }
    seeds.each { |seed| run_against_model(seed) }
  end

  def run_against_model(seed)
    use_clocks(FakeClocks.new)
    random = Random.new(seed)
    travelled_by = 0.0 # By the test
    frozen_at = nil
    adjusted_by = 0.0 # By travel!
    level, touched_at, blocked_until = 0.0, 0.0, -Float::INFINITY
    started_at = @clocks.monotonic
    log = []
    real_time = -> { (@clocks.monotonic - started_at) / 1e9 }
    model_time = -> { (frozen_at || (real_time.call + travelled_by)) + adjusted_by }

    80.times do
      operation = [:pass, :step, :step, :fillup, :block, :freeze, :travel, :return, :travel!].sample(random: random)
      amount = random.rand(0.01..30.0).round(3)
      log << [operation, amount]
      case operation
      when :pass
        @clocks.pass(amount)
      when :step
        @clocks.step(STEPS.values.sample(random: random) * random.rand(0.5..1))
      when :fillup
        now = model_time.call
        level = [[level - [now - touched_at, 0].max, 0].max + amount, 100].min
        touched_at = now
        bucket.fillup(amount)
      when :block
        blocked_until = model_time.call + amount
        block!(amount)
      when :freeze
        frozen_at ||= real_time.call + travelled_by
        Timecop.freeze(Time.now)
      when :travel
        travelled_by = (frozen_at || (real_time.call + travelled_by)) + amount - real_time.call
        frozen_at = nil
        Timecop.travel(Time.now + amount)
      when :return
        travelled_by = 0.0
        frozen_at = nil
        Timecop.return
      when :travel!
        amount -= 15
        adjusted_by += amount
        @adapter.travel!(amount)
      end

      now = model_time.call
      message = "PECORINO_CLOCK_SEED=#{seed} #{log.inspect}"
      assert_in_delta [level - [now - touched_at, 0].max, 0].max, bucket.state.level, 0.01, message
      assert_equal blocked_until > now, blocked?, message if (blocked_until - now).abs > 0.01
    end
  ensure
    Timecop.return
  end
end
