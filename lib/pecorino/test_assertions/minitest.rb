# frozen_string_literal: true

# Assertions about what your application did with its throttles. {Pecorino::TestHelper} includes them for Minitest.
#
# The `key:` can be a String (which has to match exactly), a Regexp, a {Pecorino::Throttle} or a {Pecorino::LeakyBucket}.
module Pecorino::TestAssertions::Minitest
  # Asserts that the throttle has accepted tokens. It does not matter whether they have leaked out since. Calls which got refused do not
  # count. {Pecorino::LeakyBucket#fillup} always counts with the amount requested, also if the bucket overflows or was full already.
  # A call with a negative amount is not an increment, and does not undo one.
  #
  # @example
  #   assert_throttle_incremented(key: "login:127.0.0.1") { post "/login" }
  # @example When a call costs more than one token
  #   assert_throttle_incremented(key: "wallet", requested: 20) { wallet.withdraw(20) }
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket] the throttle
  # @param requested[Numeric, nil] how many tokens a single call has requested. Two calls with 10 tokens are not a call with 20.
  # @param times[Integer, nil] the exact number of calls, with that many tokens if `requested` is given
  # @yield if a block is given only the increments made in the block count, otherwise it is all of them since the test started or
  #   `fake_pecorino.clear!` got called
  # @return [Object] the return value of the block
  def assert_throttle_incremented(key:, requested: nil, times: nil, &block)
    raise ArgumentError, "key must not be nil" if key.nil?
    increments = Pecorino::TestAssertions::Increments.new(fake_pecorino, key: key, requested: requested, times: times)
    result = increments.during(&block) if block
    assert(increments.expected?, -> { increments.failure_message })
    result
  end

  # Asserts that the block can be called that many times, and gets refused the next time. The time stands still for the throttles meanwhile,
  # so it does not matter how long the calls take. If the refused call raises, the error gets rescued.
  #
  # @example
  #   assert_throttled_after(5) { post "/login" }
  #   assert_response :too_many_requests
  # @param n_times[Integer] how many calls have to be accepted
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::TestThrottles, nil] the throttle which has to refuse the call
  # @return [void]
  def assert_throttled_after(n_times, key: nil, &block)
    limit = Pecorino::TestAssertions::Limit.new(fake_pecorino, n_times, key: key)
    assert(limit.reached?(&block), -> { limit.failure_message })
  end

  # Asserts that the throttle has not accepted tokens. It has to be used somewhere in the test though, checking it with `able_to_accept?`
  # is enough - otherwise a typo in the key would go unnoticed. If it does not get used at all see {#refute_any_throttles_incremented}
  #
  # @example
  #   refute_throttle_incremented(key: "login:127.0.0.1") { post "/login", params: {password: "correct"} }
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottles] the throttle
  # @yield if a block is given only the increments made in the block count
  # @return [Object] the return value of the block
  def refute_throttle_incremented(key:, &block)
    raise ArgumentError, "key must not be nil" if key.nil?
    increments = Pecorino::TestAssertions::Increments.new(fake_pecorino, key: key)
    result = increments.during(&block) if block
    assert(increments.refuted?, -> { increments.failure_message_when_negated })
    result
  end

  # Asserts that not a single throttle has accepted tokens
  #
  # @example
  #   refute_any_throttles_incremented { get "/" }
  # @yield if a block is given only the increments made in the block count
  # @return [Object] the return value of the block
  def refute_any_throttles_incremented(&block)
    increments = Pecorino::TestAssertions::Increments.new(fake_pecorino)
    result = increments.during(&block) if block
    assert(increments.refuted?, -> { increments.failure_message_when_negated })
    result
  end

  # Asserts that the throttle or bucket got full at some point, even if it has leaked since. The time your test takes does not matter,
  # 5 tokens will fill a bucket with the capacity of 5 no matter how far apart they are - unless the test moves the time.
  #
  # @example
  #   assert_throttle_filled(key: "uploads") { 5.times { upload(file) } }
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottles] the throttle
  # @yield if a block is given only the tokens added in the block can fill it, but what was there before still counts
  # @return [Object] the return value of the block
  def assert_throttle_filled(key:, &block)
    raise ArgumentError, "key must not be nil" if key.nil?
    filling = Pecorino::TestAssertions::Filling.new(fake_pecorino, key: key)
    result = filling.during(&block) if block
    assert(filling.expected?, -> { filling.failure_message })
    result
  end

  # Asserts that the throttle or bucket did not get full at any point. It has to be used somewhere in the test, same as with
  # {#refute_throttle_incremented}
  #
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottles] the throttle
  # @yield if a block is given only the tokens added in the block can fill it, but what was there before still counts
  # @return [Object] the return value of the block
  def refute_throttle_filled(key:, &block)
    raise ArgumentError, "key must not be nil" if key.nil?
    filling = Pecorino::TestAssertions::Filling.new(fake_pecorino, key: key)
    result = filling.during(&block) if block
    assert(filling.refuted?, -> { filling.failure_message_when_negated })
    result
  end

  # Asserts that the throttle is blocked at the moment
  #
  # @example
  #   assert_throttled(key: "login:127.0.0.1", block_for: 1.hour)
  # @param key[String, Regexp, Pecorino::Throttle] the throttle
  # @param block_for[#to_f, nil] for how many more seconds, give or take one second. The time the test itself takes is accounted for.
  # @return [void]
  def assert_throttled(key:, block_for: nil)
    raise ArgumentError, "key must not be nil" if key.nil?
    blocks = Pecorino::TestAssertions::Blocks.new(fake_pecorino, key: key, block_for: block_for)
    assert(blocks.expected?, -> { blocks.failure_message })
  end

  # Asserts that the throttle is not blocked at the moment. It may still be full and refuse the next request. It has to be used somewhere
  # in the test, same as with {#refute_throttle_incremented}
  #
  # @param key[String, Regexp, Pecorino::Throttle] the throttle
  # @return [void]
  def refute_throttled(key:)
    raise ArgumentError, "key must not be nil" if key.nil?
    blocks = Pecorino::TestAssertions::Blocks.new(fake_pecorino, key: key)
    assert(blocks.refuted?, -> { blocks.failure_message_when_negated })
  end
end
