# frozen_string_literal: true

require_relative "../test_helper"
require_relative "adapter_test_methods"
require "active_support/testing/time_helpers"
require "timecop"

class TestAdapterTest < ActiveSupport::TestCase
  include AdapterTestMethods
  include ActiveSupport::Testing::TimeHelpers

  setup { @adapter = create_adapter }
  teardown { Timecop.return }

  def create_adapter
    Pecorino::TestAdapter.new
  end

  def bucket
    @bucket ||= Pecorino::LeakyBucket.new(key: "b", capacity: 100, leak_rate: 1, adapter: @adapter)
  end

  def throttle
    @throttle ||= Pecorino::Throttle.new(key: "t", capacity: 1, over_time: 60, block_for: 3600, adapter: @adapter)
  end

  test "follows travel_to" do
    bucket.fillup(50)
    travel(20) { assert_in_delta 30, bucket.state.level, 1.1 }
    assert_in_delta 50, bucket.state.level, 1.1
  end

  test "follows Timecop.travel and Timecop.freeze" do
    bucket.fillup(50)
    Timecop.travel(Time.now + 20)
    assert_in_delta 30, bucket.state.level, 1.1
    Timecop.freeze(Time.now + 10)
    level = bucket.state.level
    assert_in_delta 20, level, 1.1
    sleep 0.05
    assert_equal level, bucket.state.level
  end

  test "does not leak while the time is frozen by Rails" do
    freeze_time do
      bucket.fillup(50)
      sleep 0.05
      assert_equal 50, bucket.state.level
    end
  end

  test "does not fill up or raise when time goes backwards" do
    bucket.fillup(50)
    travel_to(1.week.ago) do
      assert_equal 50, bucket.state.level
      assert_equal 51, bucket.fillup(1).level
    end
  end

  test "lifts the block when Rails or Timecop get past it, and has it back upon return" do
    2.times { throttle.request }
    refute throttle.able_to_accept?

    travel(3602) { assert throttle.able_to_accept? }
    refute throttle.able_to_accept?
    Timecop.travel(Time.now + 3602) { assert throttle.able_to_accept? }
    refute throttle.able_to_accept?
  end

  test "gives an exact retry_after when frozen" do
    freeze_time do
      throttle.request!
      error = assert_raises(Pecorino::Throttle::Throttled) { throttle.request! }
      assert_equal 3600, error.retry_after
      travel 600
      error = assert_raises(Pecorino::Throttle::Throttled) { throttle.request! }
      assert_equal 3000, error.retry_after
      travel 3000
      assert_nothing_raised { throttle.request! }
    end
  end

  test "travel! moves both the buckets and the blocks, and leaves Time.now alone" do
    bucket.fillup(50)
    2.times { throttle.request }
    @adapter.travel!(20)
    assert_in_delta 30, bucket.state.level, 0.1
    assert_in_delta Time.now + 3580, Pecorino::Block.blocked_until(key: "t", adapter: @adapter), 0.1

    @adapter.travel!(1.hour)
    assert throttle.able_to_accept?
    @adapter.travel!(-1.hour)
    refute throttle.able_to_accept?
  end

  test "freeze_time! stops everything except travel!" do
    @adapter.freeze_time!
    bucket.fillup(50)
    travel(20) { assert_equal 50, bucket.state.level }
    @adapter.travel!(10)
    assert_equal 40, bucket.state.level

    @adapter.unfreeze_time!
    travel(20) { assert_in_delta 20, bucket.state.level, 1.1 }
  end

  test "clear! removes buckets and blocks" do
    bucket.fillup(50)
    2.times { throttle.request }
    @adapter.clear!
    assert_equal 0, bucket.state.level
    assert throttle.able_to_accept?
  end
end
