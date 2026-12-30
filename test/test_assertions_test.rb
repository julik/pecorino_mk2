# frozen_string_literal: true

require_relative "test_helper"
require "active_support/testing/time_helpers"

class TestAssertionsTest < ActiveSupport::TestCase
  include Pecorino::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  def throttle(key = "login:127.0.0.1", capacity: 3, over_time: 60, block_for: 3600)
    Pecorino::Throttle.new(key: key, capacity: capacity, over_time: over_time, block_for: block_for)
  end

  def bucket(key = "bucket", capacity: 10, leak_rate: 1)
    Pecorino::LeakyBucket.new(key: key, capacity: capacity, leak_rate: leak_rate)
  end

  def assert_fails(*expected_messages, &block)
    message = assert_raises(Minitest::Assertion, &block).message
    expected_messages.each { |expected| assert_match expected, message }
    message
  end

  test "sees the increments in the block, and returns its value" do
    throttle.request
    assert_equal :result, assert_throttle_incremented(key: "login:127.0.0.1", requested: 2, times: 1) {
      throttle.request(2)
      :result
    }
    assert_equal :result, refute_any_throttles_incremented { :result }
    assert_throttle_incremented(key: "login:127.0.0.1", times: 2)
    throttle("signup").able_to_accept?
    refute_throttle_incremented(key: "signup")
  end

  test "fails if a String or a Regexp does not match any throttle used in the test" do
    throttle.request
    no_match = /There was no throttle.* during this test, so there is nothing to check. Is there a typo in the key\?/
    ["login:127.0.0.2", :login, /lgoin/].each do |key|
      assert_fails(no_match, /  "login:127.0.0.1": accepted 1 token/) { refute_throttle_incremented(key: key) }
      assert_fails(no_match) { refute_throttle_incremented(key: key) { throttle.request } }
      assert_fails(no_match) { refute_throttled(key: key) }
      assert_fails(no_match) { assert_throttle_incremented(key: key) }
      assert_fails(no_match) { assert_throttled(key: key) }
      assert_fails(no_match) { assert_throttled_after(1, key: key) { throttle.request } }
    end
    assert_fails(/Did you mean "login:127.0.0.1"/) { refute_throttle_incremented(key: "login:127.0.0.2") }
    assert_fails(/There was no throttle matching \/lgoin\/ during/) { refute_throttled(key: /lgoin/) }

    refute_throttle_incremented(key: /login/) {} # Has been used, just not in the block
    refute_throttle_incremented(key: throttle("signup")) # A throttle can't have a typo
    refute_throttled(key: throttle("signup"))
  end

  test "accepts a String, a Regexp, a throttle or a bucket as the key" do
    throttle.request
    ["login:127.0.0.1", /\Alogin/, throttle, bucket("login:127.0.0.1")].each do |key|
      assert_throttle_incremented(key: key)
      assert_fails(/not to be incremented/) { refute_throttle_incremented(key: key) }
    end
    [throttle("signup"), bucket].each do |key|
      refute_throttle_incremented(key: key)
      assert_fails(/but it was not/) { assert_throttle_incremented(key: key) }
    end
    [1, nil].each do |key|
      assert_raises(ArgumentError) { assert_throttle_incremented(key: key) }
      assert_raises(ArgumentError) { refute_throttled(key: key) }
    end
  end

  test "treats Symbol and String keys the same" do
    throttle(:login).request
    assert_throttle_incremented(key: "login")
    assert_throttle_incremented(key: :login)
  end

  test "refuses a throttle which does not use the test adapter" do
    other = Pecorino::Throttle.new(key: "a", capacity: 1, over_time: 1, adapter: Pecorino::Adapters::MemoryAdapter.new)
    error = assert_raises(ArgumentError) { refute_throttle_incremented(key: other) }
    assert_match(/explicit adapter/, error.message)
  end

  test "an increment which has leaked out still counts" do
    throttle.request
    travel(1.day)
    assert_equal 0, bucket("login:127.0.0.1").state.level
    assert_throttle_incremented(key: "login:127.0.0.1", requested: 1)
  end

  test "compares fractional amounts with a tolerance" do
    bucket.fillup(0.1 + 0.2)
    assert_throttle_incremented(key: //, requested: 0.3)
    assert_fails(/requesting 0.31 tokens during this test, but the accepted calls requested 0.3 tokens \(once\)/) { assert_throttle_incremented(key: //, requested: 0.31) }
  end

  test "the requested amount is per call and not a total" do
    2.times { bucket("wallet", capacity: 100).fillup_conditionally(10) }
    assert_throttle_incremented(key: "wallet", requested: 10)
    assert_throttle_incremented(key: "wallet", requested: 10, times: 2)
    message = assert_fails { assert_throttle_incremented(key: "wallet", requested: 20) }
    assert_equal <<~MESSAGE.chomp, message
      Expected throttle "wallet" to be incremented by a call requesting 20 tokens during this test, but the accepted calls requested 10 tokens (2 times).
      Throttles used during this test:
        "wallet": accepted 10 tokens (2 times)
    MESSAGE

    bucket("wallet", capacity: 100).fillup_conditionally(20)
    assert_throttle_incremented(key: "wallet", requested: 20)
    assert_throttle_incremented(key: "wallet", times: 3)
    assert_fails(/incremented 2 times by calls requesting 20 tokens.*but the accepted calls requested 10 tokens \(2 times\), 20 tokens \(once\)/) do
      assert_throttle_incremented(key: "wallet", requested: 20, times: 2)
    end
    assert_fails(/incremented once by a call requesting 10 tokens/) { assert_throttle_incremented(key: "wallet", requested: 10, times: 1) }
    assert_fails { assert_throttle_incremented(key: "wallet", times: 2) }
  end

  test "counts a fillup which overflows with the amount requested, also if the bucket was full" do
    2.times { bucket(capacity: 10).fillup(15) }
    assert_throttle_incremented(key: "bucket", requested: 15, times: 2)
  end

  test "fillups by 0 are not increments" do
    bucket.fillup(0)
    bucket.fillup_conditionally(0)
    refute_any_throttles_incremented
  end

  test "refused and blocked requests are not increments, and the message says so" do
    assert_throttle_incremented(key: //, requested: 3) { throttle.request(3) }
    refute_any_throttles_incremented { 2.times { throttle.request } }

    message = assert_fails do
      assert_throttle_incremented(key: "login:127.0.0.1", requested: 1) { throttle.request }
    end
    assert_equal <<~MESSAGE.chomp, message
      Expected throttle "login:127.0.0.1" to be incremented by a call requesting 1 token in the block, but it was not.
      It was found to be blocked once, and nothing gets added while it is.
      Throttles used in the block:
        "login:127.0.0.1": found blocked once
    MESSAGE

    test_pecorino.travel!(3600)
    bucket.fillup(2)
    test_pecorino.fill!(key: "login:127.0.0.1")
    message = assert_fails do
      assert_throttle_incremented(key: "login:127.0.0", requested: 1, times: 2)
    end
    assert_equal <<~MESSAGE.chomp, message
      There was no throttle "login:127.0.0" during this test, so there is nothing to check. Is there a typo in the key?
      Did you mean "login:127.0.0.1"?
      Throttles used during this test:
        "login:127.0.0.1": accepted 3 tokens (once); refused 1 token (once); found blocked 2 times - the capacity is 3
        "bucket": accepted 2 tokens (once)
    MESSAGE
    assert_fails(/It refused 1 token \(once\) because there was no room/) { assert_throttle_incremented(key: throttle, requested: 1) }
  end

  test "says if nothing was used at all" do
    assert_fails(/No throttles were used during this test/) { assert_throttle_incremented(key: "a") }
    throttle.request
    assert_fails(/but it was not.\nNo throttles were used in the block/) { assert_throttle_incremented(key: throttle) {} }
    assert_fails(/No throttles are blocked/) { assert_throttled(key: throttle) }
  end

  test "a negative amount is not an increment and does not undo one" do
    bucket.fillup(1)
    refute_any_throttles_incremented { bucket.fillup(-1) }
    assert_throttle_incremented(key: //, requested: 1, times: 1)
  end

  test "assert_throttled" do
    refute_throttled(key: throttle)
    throttle.request(3)
    message = assert_fails { assert_throttled(key: throttle) }
    assert_match(/only becomes blocked once `request` finds no room/, message)
    throttle.request
    assert_throttled(key: //)
    assert_throttled(key: throttle, block_for: 1.hour)
    assert_throttled(key: /login/)
    refute_throttled(key: throttle("signup"))
    assert_fails(/for 60 seconds, but it is blocked for 3\d+(\.\d)? seconds/) { assert_throttled(key: throttle, block_for: 60) }
    assert_fails(/Did you mean "login:127.0.0.1"/) { assert_throttled(key: "login:127.0.0.2") }
    message = assert_fails { refute_throttled(key: //) }
    assert_match(/Expected a throttle matching \/\/ not to be throttled, but it is.\nBlocked throttles:\n  "login:127.0.0.1": for 3/, message)

    travel(2.hours) { refute_throttled(key: //) }
    test_pecorino.travel!(30.minutes)
    assert_throttled(key: //, block_for: 30.minutes)
  end

  test "a throttle which was blocked directly is mentioned as such" do
    Pecorino::Block.set!(key: "a", block_for: 60)
    assert_throttled(key: "a")
    assert_fails(/  "a": blocked using Pecorino::Block$/) { assert_throttle_incremented(key: //) }
  end

  test "a filled throttle refuses the next request and becomes blocked" do
    test_pecorino.fill!(key: "signup")
    refute throttle("signup").able_to_accept?
    refute_throttled(key: "signup")
    assert_predicate bucket("signup").state, :full?
    refute_any_throttles_incremented
    assert_predicate throttle("signup").request, :blocked?
    assert_throttled(key: "signup", block_for: 3600)
  end

  test "a filled throttle does not leak because the test is slow, but does when travelling" do
    test_pecorino.fill!(key: "bucket")
    sleep 0.01
    assert_equal 1000, bucket(capacity: 1000, leak_rate: 100_000).state.level
    test_pecorino.travel!(5)
    assert_in_delta 5, bucket.state.level, 0.5

    freeze_time
    test_pecorino.fill!(key: "bucket")
    travel(10)
    assert_equal 0, bucket.state.level
  end

  test "clear! forgets the increments, also inside of a block" do
    throttle.request
    test_pecorino.clear!
    refute_any_throttles_incremented
    assert_throttle_incremented(key: //, requested: 1) do
      throttle.request
      test_pecorino.clear!
      throttle.request
    end
  end

  test "sees what other threads do" do
    assert_throttle_incremented(key: //, requested: 1, times: 40) do
      4.times.map { Thread.new { 10.times { throttle(capacity: 50).request } } }.each(&:join)
    end
  end

  test "passes exceptions through" do
    assert_raises(KeyError) { assert_throttle_incremented(key: //) { raise KeyError } }
  end

  test "counts as an assertion" do
    count_before = assertions
    refute_any_throttles_incremented
    refute_throttled(key: throttle)
    assert_equal count_before + 2, assertions
  end

  test "blocks in the cache of a CachedThrottle do not outlive clear! and travel!" do
    cached = Pecorino::CachedThrottle.new(ActiveSupport::Cache::MemoryStore.new, throttle(capacity: 1))
    [-> { test_pecorino.clear! }, -> { test_pecorino.travel!(3600) }].each do |reset|
      cached.request!
      2.times { assert_raises(Pecorino::Throttle::Throttled) { cached.request! } }
      reset.call
      assert_predicate cached, :able_to_accept?
    end
  end

  test "a cached block follows time travel in both directions" do
    cached = Pecorino::CachedThrottle.new(ActiveSupport::Cache::MemoryStore.new, throttle(capacity: 1, block_for: 60))
    2.times { cached.request }
    travel(2.minutes) { assert_predicate cached, :able_to_accept? }
    refute_predicate cached, :able_to_accept?

    test_pecorino.freeze_time!
    travel(2.minutes) { refute_predicate cached, :able_to_accept? }
  end

  class RealHost < ActiveSupport::TestCase
    include Pecorino::TestHelper

    use_real_pecorino!
    def self.runnable_methods = []
    def test_increment = refute_any_throttles_incremented
    def test_throttled = refute_throttled(key: "a")
  end

  test "explains itself when used with the real adapter" do
    [:test_increment, :test_throttled].each do |name|
      assert_match(/uses the real one. Call use_test_pecorino!/, RealHost.new(name).run.failure.message)
    end
  end
end
