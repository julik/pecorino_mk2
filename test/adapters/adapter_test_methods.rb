# frozen_string_literal: true

# The module contains the conformance tests for a storage adapter for Pecorino. A well-behaved adapter
# should pass all of these tests. When creating a new adapter include this module in your test case
# and overload the `create_adapter` method
module AdapterTestMethods
  LEVEL_DELTA = 0.1

  def adapter
    @adapter ||= create_adapter
  end

  def create_adapter
    raise "Adapter test subclass needs to return an adapter implementation from here."
  end

  def random_key
    SecureRandom.hex(8)
  end

  def test_state_returns_zero_for_nonexistent_bucket
    k = random_key
    leak_rate = 0.01
    capacity = 3

    level, is_full = adapter.state(key: k, capacity: capacity, leak_rate: leak_rate)
    assert_equal 0, level
    assert_equal is_full, false
  end

  def test_bucket_lifecycle_with_unbounded_fillups
    k = random_key
    leak_rate = 2
    capacity = 1

    level, is_full = adapter.add_tokens(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: 0.3)
    assert_in_delta level, 0.3, LEVEL_DELTA
    assert_equal false, is_full

    level, is_full = adapter.add_tokens(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: 0.35)
    assert_in_delta level, 0.65, LEVEL_DELTA
    assert_equal false, is_full

    level, is_full = adapter.add_tokens(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: 0.7)
    assert_in_delta level, 1.0, LEVEL_DELTA
    assert_equal true, is_full

    level, _ = adapter.state(key: k, capacity: capacity, leak_rate: leak_rate)
    assert_in_delta level, 1.0, LEVEL_DELTA

    sleep(0.25)
    level, _ = adapter.state(key: k, capacity: capacity, leak_rate: leak_rate)
    assert_in_delta level, 0.5, LEVEL_DELTA

    sleep(0.25)
    level, _ = adapter.state(key: k, capacity: capacity, leak_rate: leak_rate)
    assert_in_delta level, 0.0, LEVEL_DELTA

    sleep(0.25)
    level, _ = adapter.state(key: k, capacity: capacity, leak_rate: leak_rate)
    assert_in_delta level, 0.0, LEVEL_DELTA
  end

  def test_clamps_fillup_with_negative_value
    k = random_key
    leak_rate = 1.1
    capacity = 15

    level, _, _ = adapter.state(key: k, leak_rate: leak_rate, capacity: capacity)
    assert_in_delta level, 0, 0.0001

    level, _, _ = adapter.add_tokens(key: k, leak_rate: leak_rate, capacity: capacity, n_tokens: -10)
    assert_in_delta level, 0, 0.1
  end

  def test_bucket_lifecycle_with_negative_fillups
    k = random_key
    leak_rate = 0.01
    capacity = 1

    level, is_full = adapter.add_tokens(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: 1)
    assert_in_delta level, 1.0, LEVEL_DELTA
    assert_equal true, is_full

    level, is_full = adapter.add_tokens(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: -0.35)
    assert_in_delta level, 0.65, LEVEL_DELTA
    assert_equal false, is_full

    level, is_full = adapter.add_tokens(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: -0.4)
    assert_in_delta level, 0.25, LEVEL_DELTA
    assert_equal false, is_full

    level, is_full = adapter.add_tokens(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: -0.4)
    assert_in_delta level, 0.0, LEVEL_DELTA
    assert_equal false, is_full
  end

  def test_bucket_add_tokens_conditionally_accepts_single_fillup_to_capacity
    k = random_key
    leak_rate = 0.01
    capacity = 1

    level, is_full, did_accept = adapter.add_tokens_conditionally(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: 1)
    assert_in_delta level, 1.0, LEVEL_DELTA
    assert_equal is_full, true
    assert_equal did_accept, true
  end

  def test_bucket_add_tokens_conditionally_accepts_multiple_fillups_to_capacity
    k = random_key
    leak_rate = 0.01
    capacity = 1

    level, _, did_accept = adapter.add_tokens_conditionally(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: 0.5)
    assert_in_delta level, 0.5, LEVEL_DELTA
    assert_equal did_accept, true

    level, _, did_accept = adapter.add_tokens_conditionally(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: 0.5)
    assert_in_delta level, 1.0, LEVEL_DELTA
    assert_equal did_accept, true
  end

  def test_bucket_lifecycle_rejects_single_fillup_above_capacity
    k = random_key
    leak_rate = 0.01
    capacity = 1

    level, is_full, did_accept = adapter.add_tokens_conditionally(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: 1.2)
    assert_in_delta level, 0.0, LEVEL_DELTA
    assert_equal is_full, false
    assert_equal did_accept, false
  end

  def test_bucket_lifecycle_rejects_conditional_fillup_that_would_overflow
    k = random_key
    leak_rate = 0.01
    capacity = 1

    3.times do
      _level, is_full, did_accept = adapter.add_tokens_conditionally(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: 0.3)
      assert_equal is_full, false
      assert_equal did_accept, true
    end

    level, is_full, did_accept = adapter.add_tokens_conditionally(key: k, capacity: capacity, leak_rate: leak_rate, n_tokens: 0.3)
    assert_in_delta level, 0.9, LEVEL_DELTA
    assert_equal is_full, false
    assert_equal did_accept, false
  end

  def test_bucket_lifecycle_handles_conditional_fillup_in_steps
    key = random_key
    leak_rate = 1.0
    capacity = 1.0

    counter = 0
    try_fillup = ->(fillup_by, should_have_reached_level, should_have_accepted) {
      counter += 1
      level, _, did_accept = adapter.add_tokens_conditionally(key: key, capacity: capacity, leak_rate: leak_rate, n_tokens: fillup_by)
      assert_equal did_accept, should_have_accepted, "Update #{counter} did_accept should be #{should_have_accepted}"
      assert_in_delta should_have_reached_level, level, 0.1
    }

    try_fillup.call(1.1, 0.0, false) # Oversized fillup must be refused outright
    try_fillup.call(0.3, 0.3, true)
    try_fillup.call(0.3, 0.6, true)
    try_fillup.call(0.3, 0.9, true)
    try_fillup.call(0.3, 0.9, false) # Would take the bucket to 1.2, so must be rejected

    sleep(0.2) # Leak out 0.2 tokens

    try_fillup.call(0.3, 1.0, true)
    try_fillup.call(-2, 0.0, true) # A negative fillup is permitted since it will never take the bucket above capacity
    try_fillup.call(1.0, 1.0, true) # Filling up in one step should be permitted
  end

  def test_bucket_lifecycle_allows_conditional_fillup_after_leaking_out
    12.times do |i|
      key = random_key
      capacity = 30
      leak_rate = capacity / 0.5

      _, _, did_accept = adapter.add_tokens_conditionally(key: key, capacity: capacity, leak_rate: leak_rate, n_tokens: 29.6)
      assert did_accept, "Should have accepted the topup on iteration #{i}"

      _, _, did_accept = adapter.add_tokens_conditionally(key: key, capacity: capacity, leak_rate: leak_rate, n_tokens: 10)
      refute did_accept, "Should have refused the topup on iteration #{i}"

      sleep 0.6 # Spend enough time to allow the bucket to leak out completely
      _, _, did_accept = adapter.add_tokens_conditionally(key: key, capacity: capacity, leak_rate: leak_rate, n_tokens: 1)
      assert did_accept, "Once the bucket has leaked out to 0 the fillup should be accepted again on iteration #{i}"
    end
  end

  def test_fillup_after_leaking_out_does_not_get_consumed_by_the_leak
    key = random_key
    adapter.add_tokens(key: key, capacity: 100, leak_rate: 10, n_tokens: 1)
    sleep 0.5 # Enough for 5 tokens to leak out, but there is just 1
    level, _ = adapter.add_tokens(key: key, capacity: 100, leak_rate: 10, n_tokens: 5)
    assert_in_delta 5, level, LEVEL_DELTA
  end

  def test_conditional_fillup_with_zero_tokens_is_accepted
    _, _, did_accept = adapter.add_tokens_conditionally(key: random_key, capacity: 1, leak_rate: 1, n_tokens: 0)
    assert_equal true, did_accept
  end

  def test_rejected_fillups_do_not_slow_down_the_leak
    key = random_key
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    adapter.add_tokens(key: key, capacity: 100, leak_rate: 100, n_tokens: 100)
    until Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at > 0.5
      adapter.add_tokens_conditionally(key: key, capacity: 100, leak_rate: 100, n_tokens: 100)
    end
    level, _ = adapter.state(key: key, capacity: 100, leak_rate: 100)
    assert_in_delta 100 - ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 100), level, 5
  end

  def test_prune_retains_live_buckets_and_blocks
    key = random_key
    adapter.add_tokens(key: key, capacity: 100, leak_rate: 0.01, n_tokens: 50)
    adapter.set_block(key: key, block_for: 60)
    adapter.prune
    level, _ = adapter.state(key: key, capacity: 100, leak_rate: 0.01)
    assert_in_delta 50, level, LEVEL_DELTA
    assert adapter.blocked_until(key: key)
  end

  def test_cancelled_reservation_gives_back_the_tokens
    options = {key: random_key, capacity: 10, leak_rate: 0.01, adapter: adapter}
    throttle, bucket = Pecorino::Throttle.new(**options), Pecorino::LeakyBucket.new(**options)
    throttle.request!(3)
    reservation = throttle.reserve!(4)
    assert_in_delta 7, bucket.state.level, LEVEL_DELTA
    reservation.cancel
    assert_in_delta 3, bucket.state.level, LEVEL_DELTA
  end

  def test_cancelled_reservation_does_not_give_back_leaked_tokens
    options = {key: random_key, capacity: 100, leak_rate: 20, adapter: adapter}
    throttle, bucket = Pecorino::Throttle.new(**options), Pecorino::LeakyBucket.new(**options)
    reservation = throttle.reserve!(5)
    sleep 0.4 # All 5 will have leaked out
    level = bucket.fillup(50).level
    reservation.cancel
    assert_in_delta level, bucket.state.level, 3 # ...and not 45, which would be at the expense of the second fillup
  end

  def test_set_block_sets_a_block
    key = random_key
    now = Time.now.utc
    block_duration_s = 2.2

    assert_nil adapter.blocked_until(key: key)

    set_block_result = adapter.set_block(key: key, block_for: block_duration_s)
    assert_kind_of Time, set_block_result
    assert_in_delta now + block_duration_s, set_block_result, 0.1

    blocked_until = adapter.blocked_until(key: key)
    assert_in_delta blocked_until, set_block_result, 0.1
  end

  def test_set_block_does_not_set_block_in_the_past
    key = random_key
    assert_nil adapter.blocked_until(key: key)
    assert_raise(ArgumentError) { adapter.set_block(key: key, block_for: -20) }
    assert_nil adapter.blocked_until(key: key)
  end

  def test_set_block_does_not_set_block_which_would_expire_immediately
    key = random_key
    assert_nil adapter.blocked_until(key: key)
    assert_raise(ArgumentError) { adapter.set_block(key: key, block_for: 0) }
    assert_nil adapter.blocked_until(key: key)
  end

  def test_prune
    key = random_key
    capacity = 30
    leak_rate = capacity / 0.5

    adapter.add_tokens_conditionally(key: key, capacity: capacity, leak_rate: leak_rate, n_tokens: 29.6)
    adapter.set_block(key: key, block_for: 0.5)

    sleep 2

    # Both the leaky bucket and the block should have expired by now, and `prune` should not raise
    assert_nothing_raised { adapter.prune }
    assert_nil adapter.blocked_until(key: key)
  end
end
