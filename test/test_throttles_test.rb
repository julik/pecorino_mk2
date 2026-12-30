# frozen_string_literal: true

require_relative "test_helper"
require "timecop"
require "active_support/core_ext/integer/time"

class TestThrottlesTest < ActiveSupport::TestCase
  include Pecorino::TestHelper

  def throttle(key, capacity: 4, over_time: 60, **options)
    Pecorino::Throttle.new(key: key, capacity: capacity, over_time: over_time, **options)
  end

  def log_in(name)
    ["ip:127.0.0.1", "account:#{name}"].each { |key| throttle(key).request! }
  end

  def refused?(...) = throttle(...).request.blocked?

  test "throttles_touched returns the throttles used in the block, or since the start of the test" do
    assert_empty test_pecorino.throttles_touched
    log_in "jane"
    assert_equal ["ip:127.0.0.1", "account:bob"], test_pecorino.throttles_touched { log_in "bob" }.keys
    assert_equal ["ip:127.0.0.1", "account:jane", "account:bob"], test_pecorino.throttles_touched.keys
    assert_empty test_pecorino.throttles_touched {}
    assert_equal ["account:jane", "account:bob"], test_pecorino.throttles_touched(key: /\Aaccount/).keys
  end

  test "throttles_touched includes what only got checked, blocked or refused" do
    touched = test_pecorino.throttles_touched do
      throttle("checked").able_to_accept?
      throttle("refused").request(5)
      Pecorino::Block.blocked_until(key: "block")
      Pecorino::LeakyBucket.new(key: "bucket", capacity: 1, leak_rate: 1).state
      throttle("zero").request(0)
    end
    assert_equal %w[checked refused block bucket zero], touched.keys
    assert_equal ["refused"], test_pecorino.throttles_touched { throttle("refused").request }.keys
  end

  test "allows to compare what different users touch, and to fill only some of it" do
    janes = test_pecorino.throttles_touched { log_in "jane" }
    bobs = test_pecorino.throttles_touched { log_in "bob" }
    assert_kind_of Pecorino::TestThrottles, janes & bobs
    assert_equal ["ip:127.0.0.1"], (janes & bobs).keys
    assert_equal 3, (janes | bobs).size
    assert_equal janes | bobs, bobs | janes
    refute_equal janes, bobs

    assert_raises(ArgumentError) { (janes - janes).fill! }
    (janes - bobs).fill!
    assert_raises(Pecorino::Throttle::Throttled) { log_in "jane" }
    log_in "bob"
    assert_throttled(key: janes - bobs)
    refute_throttled(key: bobs)
  end

  test "assertions need all of the throttles in a collection to match" do
    both = test_pecorino.throttles_touched { log_in "jane" }
    assert_throttle_incremented(key: both, times: 1)
    throttle("ip:127.0.0.1").request
    assert_raises(Minitest::Assertion) { assert_throttle_incremented(key: both, times: 1) }

    both.first.fill!
    throttle(both.first.key).request
    assert_match(/some of them are not/, assert_raises(Minitest::Assertion) { assert_throttled(key: both) }.message)
    assert_raises(Minitest::Assertion) { assert_throttled(key: both - both) }
  end

  test "a handle shows the throttle as it is now" do
    test_pecorino.freeze_time!
    handle = test_pecorino.throttles_touched { throttle("a").request! }.first
    assert_equal ["a", 4, 1.0, false], [handle.key, handle.capacity, handle.level, handle.blocked?]
    throttle("a").request(4)
    assert_predicate handle, :blocked?
    assert_match(/"a" 1.0 of 4.0 tokens blocked/, handle.inspect)
    test_pecorino.travel!(60)
    assert_equal [0.0, false], [handle.level, handle.blocked?]
    assert_empty test_pecorino.throttles_touched { handle.level && handle.blocked? && handle.inspect }

    unknown = test_pecorino.throttles_touched { Pecorino::Block.set!(key: "b", block_for: 1) }.first
    assert_equal [nil, nil, true], [unknown.capacity, unknown.level, unknown.blocked?]
  end

  test "fill! applies to throttles which are not there yet" do
    test_pecorino.fill!(key: /\Aaccount/)
    refute refused?("ip")
    assert refused?("account:jane")
    test_pecorino.fill!
    assert refused?("ip")
    assert refused?("something else")
  end

  test "fill! can leave some room" do
    test_pecorino.fill!(leaving: 2)
    refute refused?("a", over_time: 86400)
    refute refused?("a", over_time: 86400)
    assert refused?("a", over_time: 86400)
    test_pecorino.fill!(key: "b", leaving: 100)
    assert_equal 0.0, Pecorino::LeakyBucket.new(key: "b", capacity: 3, leak_rate: 1).state.level
  end

  test "the last fill! or drain! wins" do
    test_pecorino.fill!
    test_pecorino.fill!(key: "a", leaving: 1)
    refute refused?("a")
    assert refused?("a")
    assert refused?("b")

    test_pecorino.drain!(key: "a")
    4.times { refute refused?("a") }
    assert refused?("a")
    assert refused?("b")
    assert refused?("c")
    test_pecorino.drain!
    refute refused?("a")
    refute refused?("b")
    refute refused?("new")
  end

  test "nothing but drain! opens a filled throttle" do
    fast = Pecorino::LeakyBucket.new(key: "fast", capacity: 10, leak_rate: 1_000_000_000)
    throttle = throttle("throttle", block_for: 1)
    test_pecorino.fill!
    [
      -> {},
      -> { travel 1.year },
      -> { travel_back },
      -> { Timecop.travel(Time.now + 1.year) },
      -> { Timecop.return },
      -> { test_pecorino.travel!(1.year) },
      -> { test_pecorino.travel!(-2.years) },
      -> { test_pecorino.freeze_time! },
      -> { test_pecorino.unfreeze_time! },
      -> { fast.fillup(1) && fast.fillup(-5) },
      -> { throttle.request(-5) },
      -> { Pecorino.prune! }
    ].each_with_index do |action, i|
      action.call
      refute fast.able_to_accept?(1), "After #{i}"
      refute_predicate fast.fillup_conditionally(0.001), :accepted?, "After #{i}"
      assert_equal [10.0, true], [fast.state.level, fast.state.full?], "After #{i}"
      refute throttle.able_to_accept?, "After #{i}"
      assert_predicate throttle.request, :blocked?, "After #{i}"
    end
    test_pecorino.drain!
    assert fast.able_to_accept?(10)
    assert throttle.able_to_accept?(4)
  end

  test "the room left by fill! does not leak, and a refund gives back no more than that" do
    bucket = Pecorino::LeakyBucket.new(key: "a", capacity: 10, leak_rate: 1_000_000_000)
    accepted = ->(n) { bucket.fillup_conditionally(n).accepted? }
    test_pecorino.fill!(key: "a", leaving: 2)
    assert_equal 8, bucket.state.level
    refute accepted.call(3)
    assert_equal [true, true, false], [1, 1, 1].map(&accepted)
    test_pecorino.travel!(1.year)
    refute accepted.call(1)
    bucket.fillup(-5)
    assert_equal [true, false], [2, 1].map(&accepted)
    assert_raises(ArgumentError) { test_pecorino.fill!(leaving: -1) }
  end

  test "fill! with refusals: opens after that many attempts" do
    test_pecorino.fill!(refusals: 2)
    assert_equal [true, true, false], 3.times.map { refused?("request") }
    checked = throttle("able_to_accept?")
    assert_equal [false, false, true], 3.times.map { checked.able_to_accept? }
    bucket = Pecorino::LeakyBucket.new(key: "bucket", capacity: 3, leak_rate: 0.001)
    assert_equal [false, false, true, true, true, false], 6.times.map { bucket.fillup_conditionally(1).accepted? }
    cached = Pecorino::CachedThrottle.new(ActiveSupport::Cache::MemoryStore.new, throttle("cached"))
    assert_equal [true, true, false], 3.times.map { cached.request.blocked? }

    [0, -1, 1.5].each { |refusals| assert_raises(ArgumentError) { test_pecorino.fill!(refusals: refusals) } }
  end

  test "fill! with a block drains the throttle afterwards, also after an error" do
    cached = Pecorino::CachedThrottle.new(ActiveSupport::Cache::MemoryStore.new, throttle("a"))
    assert_equal true, test_pecorino.fill!(key: "a") { cached.request.blocked? }
    refute_predicate cached.request, :blocked?
    assert_raises(Pecorino::Throttle::Throttled) { test_pecorino.fill!(key: "a") { cached.request! } }
    refute_predicate cached.request, :blocked?
  end

  test "drain! releases code which waits for the throttle in another thread" do
    test_pecorino.fill!(key: "a")
    refused, passed = Queue.new, Queue.new
    waiting = Thread.new do
      refused << true while refused?("a")
      passed << true
    end
    3.times { refused.pop }
    assert_empty passed
    test_pecorino.drain!(key: "a")
    assert passed.pop(timeout: 5)
  ensure
    waiting&.kill
  end

  test "handles can be filled and drained" do
    log_in "jane"
    touched = test_pecorino.throttles_touched
    touched.fill!
    assert_raises(Pecorino::Throttle::Throttled) { log_in "jane" }
    touched.first.drain!
    refute refused?("ip:127.0.0.1")
    assert refused?("account:jane")
    touched.drain!
    log_in "jane"
    assert_raises(ArgumentError) { (touched - touched).drain! }
  end

  test "works for leaky buckets without a throttle" do
    bucket = Pecorino::LeakyBucket.new(key: "uploads", capacity: 4, leak_rate: 1)
    assert_throttle_incremented(key: "uploads", requested: 3) { bucket.fillup(3) }
    assert_throttle_incremented(key: "uploads", requested: 1) { bucket.fillup_conditionally(1) }
    assert_equal ["uploads"], test_pecorino.throttles_touched { bucket.able_to_accept?(1) }.keys

    handle = test_pecorino.throttles_touched.sole
    assert_equal 4, handle.level
    refute_predicate handle, :blocked?
    refute_throttled(key: "uploads")
    assert_throttle_filled(key: "uploads")
    refute_throttle_incremented(key: "uploads") { bucket.fillup_conditionally(1) }

    test_pecorino.travel!(1)
    assert_equal 3, handle.level
    assert_throttle_filled(key: "uploads") # Not anymore, but it was
    test_pecorino.travel!(3)
    assert_throttled_after(4, key: "uploads") { bucket.fillup_conditionally(1) }

    test_pecorino.fill!(key: "uploads", leaving: 1)
    assert_predicate bucket.fillup_conditionally(1), :accepted?
    refute_predicate bucket.fillup_conditionally(1), :accepted?
    assert_equal 4, handle.level
  end

  test "explains that a plain fillup does not refuse anything" do
    bucket = Pecorino::LeakyBucket.new(key: "uploads", capacity: 2, leak_rate: 0.001)
    message = assert_raises(Minitest::Assertion) { assert_throttled_after(2) { bucket.fillup(1) } }.message
    assert_match(/`LeakyBucket#fillup` never refuses, for that check whether it has been filled.*"uploads": accepted 1 token \(3 times\); overflowed once/m, message)
    message = assert_raises(Minitest::Assertion) { assert_throttled(key: bucket) }.message
    assert_match(/A `LeakyBucket` never does, for that check whether it has been filled/, message)
  end

  test "assert_throttle_filled does not depend on how quickly the bucket leaks or how slow the test is" do
    [0.000001, 0.1, 1000].each do |leak_rate|
      bucket = Pecorino::LeakyBucket.new(key: "rate #{leak_rate}", capacity: 5, leak_rate: leak_rate)
      refute_throttle_filled(key: bucket) { 4.times { sleep(0.001) && bucket.fillup(1) } }
      assert_equal :result, assert_throttle_filled(key: bucket) { sleep(0.001) && bucket.fillup(1) && :result }
      sleep(0.006)
      assert_throttle_filled(key: /\Arate/)
      assert_equal 5, test_pecorino.throttles_touched(key: bucket).sole.level
    end
  end

  test "assert_throttle_filled takes into account that the test has moved the time" do
    bucket = Pecorino::LeakyBucket.new(key: "a", capacity: 5, leak_rate: 1)
    [
      ->(duration) { test_pecorino.travel!(duration) },
      ->(duration) { travel(duration, with_usec: true) },
      ->(duration) {
        freeze_time(with_usec: true)
        sleep 0.01
        travel(duration, with_usec: true)
      }
    ].each do |move|
      test_pecorino.clear!
      bucket.fillup(4)
      move.call(2)
      refute_throttle_filled(key: "a") { bucket.fillup(2) }
      assert_throttle_filled(key: "a") { bucket.fillup(1) }
      travel_back
    end
  end

  test "assert_throttle_filled only counts what has been accepted" do
    test_pecorino.fill!(key: "a", leaving: 1)
    refute_throttle_filled(key: "a") { throttle("a").request(2) }
    test_pecorino.fill!(key: "b", leaving: 1)
    sleep 0.002
    assert_throttle_filled(key: "b") { throttle("b").request }
    refute_throttle_filled(key: "b") { throttle("b").request }

    message = assert_raises(Minitest::Assertion) { assert_throttle_filled(key: "b") { throttle("b").request } }.message
    assert_match(/Expected throttle "b" to fill up in the block, but it did not.\nNothing was added to it/, message)
    3.times { throttle("c").request }
    message = assert_raises(Minitest::Assertion) { assert_throttle_filled(key: "c") }.message
    assert_match(/The highest level of "c" was 3 of 4.\nThrottles used/, message)
    message = assert_raises(Minitest::Assertion) { refute_throttle_filled(key: "b") }.message
    assert_match(/Expected throttle "b" not to fill up during this test, but it did/, message)
    assert_raises(Minitest::Assertion) { assert_throttle_filled(key: test_pecorino.throttles_touched) }
    assert_match(/Is there a typo/, assert_raises(Minitest::Assertion) { refute_throttle_filled(key: "typo") }.message)
    assert_raises(ArgumentError) { assert_throttle_filled(key: nil) }
  end

  test "clear! forgets the fills" do
    test_pecorino.fill!
    test_pecorino.clear!
    refute refused?("a")
  end

  test "assert_throttled_after checks for the exact limit" do
    assert_throttled_after(4) { throttle("a").request }
    assert_throttled_after(4, key: "b") { throttle("b").request! }
    assert_throttled_after(0) { throttle("b").request! }

    too_low = assert_raises(Minitest::Assertion) { assert_throttled_after(5) { throttle("c").request } }.message
    assert_match(/to accept the call 5 times and to refuse the next one, but call 5 already was./, too_low)
    too_high = assert_raises(Minitest::Assertion) { assert_throttled_after(2) { throttle("d").request } }.message
    assert_match(/but call 3 was let through as well.\n.*"d": accepted 1 token \(3 times\)/m, too_high)
    other = assert_raises(Minitest::Assertion) { assert_throttled_after(4, key: throttle("e")) { throttle("f").request } }.message
    assert_match(/throttle "e" .* but call 5 was let through/, other)
  end

  test "assert_throttled_after works if the application only asks whether the throttle is able to accept" do
    login = ->(throttle) { throttle.request! if throttle.able_to_accept? }
    assert_throttled_after(4) { login.call(throttle("a")) }
    assert_raises(Minitest::Assertion) { assert_throttled_after(3) { login.call(throttle("b")) } }
    bucket = Pecorino::LeakyBucket.new(key: "c", capacity: 4, leak_rate: 1)
    assert_throttled_after(4) { bucket.fillup_conditionally(1) && bucket.state }
  end

  test "assert_throttled_after does not depend on the bucket leaking, and lets the time go on afterwards" do
    assert_throttled_after(4) do
      sleep 0.002
      throttle("fast", over_time: 0.003).request
    end
    test_pecorino.travel!(1)
    refute refused?("fast", over_time: 0.003)

    test_pecorino.freeze_time!
    assert_throttled_after(4) { throttle("a").request }
    level = test_pecorino.level_of("a")
    sleep 0.002
    assert_equal level, test_pecorino.level_of("a")
  end

  test "assert_throttled_after rescues the error of the refused call, but nothing else" do
    assert_throttled_after(4) { throttle("a").request! }
    assert_throttled_after(4) { raise "Wrapped" if refused?("b") }
    assert_raises(RuntimeError) { assert_throttled_after(4) { raise "Unrelated" } }
    assert_raises(ArgumentError) { assert_throttled_after(1.5) {} }
  end

  test "an adapter assigned in the test is gone after it" do
    Pecorino.adapter = other = Pecorino::Adapters::MemoryAdapter.new
    assert_same other, Pecorino.adapter
    Pecorino.adapter = test_pecorino
  end
end
