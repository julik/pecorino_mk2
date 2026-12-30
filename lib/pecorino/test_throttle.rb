# frozen_string_literal: true

# A throttle or leaky bucket which was used in a test. Obtain it from {Pecorino::TestAdapter#throttles_touched}. It shows the throttle as it
# is now, and not as it was at the time.
class Pecorino::TestThrottle
  # @return [String]
  attr_reader :key

  # @api private
  attr_reader :adapter

  # @api private
  def initialize(adapter, key)
    @adapter = adapter
    @key = key
  end

  # @return [Numeric, nil] nil if the throttle was blocked every time, as the capacity is not looked at then
  def capacity
    @adapter.capacity_of(key)
  end

  # The current level. It only leaks when the test moves the time, and not because the test takes time - so it can be higher than
  # the `level` from the state of the bucket. If you want to know whether something has filled it use `assert_throttle_filled`
  #
  # @return [Float, nil] nil if the capacity is not known
  def level
    @adapter.level_of(key)
  end

  # @return [Boolean] always false for a {Pecorino::LeakyBucket}, since only throttles have a block
  def blocked?
    @adapter.remaining_blocks.key?(key)
  end

  # Makes the throttle refuse requests until it gets drained, see {Pecorino::TestAdapter#fill!}
  def fill!(**options, &block)
    @adapter.fill!(key: self, **options, &block)
  end

  # Makes the throttle accept requests again, see {Pecorino::TestAdapter#drain!}
  #
  # @return [void]
  def drain!
    @adapter.drain!(key: self)
  end

  # Throttles with the same key are the same throttle
  def ==(other)
    other.is_a?(self.class) && other.key == key
  end
  alias_method :eql?, :==

  def hash
    key.hash
  end

  def inspect
    "#<#{self.class} #{key.inspect}#{" #{level.round(2)} of #{capacity} tokens" if capacity}#{" blocked" if blocked?}>"
  end
end
