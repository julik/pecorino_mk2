# frozen_string_literal: true

# Makes the built-in rate limiting of Rails controllers use Pecorino. Pass it as the `store:` of `rate_limit`:
#
#     class SessionsController < ApplicationController
#       rate_limit to: 10, within: 3.minutes, only: :create, store: Pecorino::RateLimitStore.new
#     end
#
# This is not a complete `ActiveSupport::Cache::Store` and can't be used for caching - it only does what `rate_limit` needs.
# The limit gets enforced using a {Pecorino::Throttle}, with the `to:` as `capacity` and the `within:` as `over_time`.
class Pecorino::RateLimitStore
  # Stands in for the number of requests made. `rate_limit` does not tell the store what the limit is, and only
  # compares the return value of `increment` with it afterwards: `count > to`. A throttle can't do much without
  # knowing its capacity, so the request to the throttle gets made at the moment of comparison.
  class Count
    def initialize(amount, &request)
      @amount = amount
      @request = request
      @exceeded_per_limit = {}
    end

    # Tells whether the request goes over the limit. Comparing to the same limit again does not perform
    # another request.
    #
    # @param other[Numeric] the `to:` of the `rate_limit`
    # @return [Boolean]
    def >(other)
      @exceeded_per_limit.fetch(other) { @exceeded_per_limit[other] = @request.call(other) }
    end

    # The leaky bucket does not count requests, so this is the lowest count consistent with the outcome. Rails
    # includes it in the `rate_limit.action_controller` notification.
    #
    # @return [Integer]
    def to_i
      exceeded_limit, _ = @exceeded_per_limit.find { |_limit, exceeded| exceeded }
      exceeded_limit.to_i + @amount
    end

    def to_s
      to_i.to_s
    end
    alias_method :inspect, :to_s
    alias_method :as_json, :to_i
  end

  # @param block_for[Numeric] the number of seconds to refuse requests for once the limit has been exceeded.
  #   Defaults to the `within:` of the `rate_limit`
  # @param adapter[Pecorino::Adapters::BaseAdapter] a compatible adapter. Defaults to `Pecorino.adapter` at the time
  #   of the request, so the store may be created before Pecorino gets configured.
  def initialize(block_for: nil, adapter: nil)
    @block_for = block_for
    @adapter = adapter
  end

  # Gets called by `rate_limit` for every request
  #
  # @param name[String] the key of the rate limit, used as the key of the throttle
  # @param amount[Numeric] how many tokens to add
  # @param expires_in[Numeric] the `within:` of the `rate_limit`
  # @return [Count]
  def increment(name, amount = 1, expires_in:)
    Count.new(amount) do |limit|
      # A bucket without any capacity can't leak either
      next true unless limit.positive?

      throttle = Pecorino::Throttle.new(key: name, capacity: limit, over_time: expires_in, block_for: @block_for, adapter: @adapter || Pecorino.adapter)
      throttle.request(amount).blocked?
    end
  end
end
