# frozen_string_literal: true

# Matchers for what your application did with its throttles. {Pecorino::TestHelper} includes them for RSpec.
#
# The key can be a String (which has to match exactly), a Regexp, a {Pecorino::Throttle} or a {Pecorino::LeakyBucket}.
# If you omit it any throttle will do.
module Pecorino::TestAssertions::RSpec
  # Checks that the throttle has accepted tokens in the block. It does not matter whether they have leaked out since. Calls which got
  # refused do not count. {Pecorino::LeakyBucket#fillup} always counts with the amount requested, also if the bucket overflows or was
  # full already. A call with a negative amount is not an increment, and does not undo one.
  #
  # @example
  #   expect { post "/login" }.to increment_throttle("login:127.0.0.1")
  #   expect { wallet.withdraw(20) }.to increment_throttle("wallet").requesting(20).once
  #   expect { get "/" }.not_to increment_throttle
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, nil] the throttle
  def increment_throttle(key = nil)
    Pecorino::TestAssertions::IncrementThrottle.new(test_pecorino, key)
  end

  # Checks that the block can be called that many times, and gets refused the next time. The time stands still for the throttles meanwhile,
  # so it does not matter how long the calls take. If the refused call raises, the error gets rescued.
  #
  # @example
  #   expect { post "/login" }.to be_throttled_after(5)
  # @param n_times[Integer] how many calls have to be accepted
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::TestThrottles, nil] the throttle which has to refuse the call
  def be_throttled_after(n_times, key: nil)
    Pecorino::TestAssertions::BeThrottledAfter.new(test_pecorino, n_times, key: key)
  end

  # Checks that the throttle is blocked at the moment, and with `for` how much longer that lasts - give or take one second
  #
  # @example
  #   expect("login:127.0.0.1").to be_throttled.for(1.hour)
  def be_throttled
    Pecorino::TestAssertions::BeThrottled.new(test_pecorino)
  end
end
