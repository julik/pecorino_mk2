# frozen_string_literal: true

# The throttles which were used in a test, in the order of their first use. Obtain them from {Pecorino::TestAdapter#throttles_touched}.
# This is always a collection, also if there is just one throttle or none.
class Pecorino::TestThrottles
  include Enumerable

  # @api private
  def initialize(throttles)
    @throttles = throttles.to_a.uniq
  end

  # @yieldparam throttle [Pecorino::TestThrottle]
  def each(&block)
    return enum_for(:each) { size } unless block
    @throttles.each(&block)
    self
  end

  # @return [Array<String>]
  def keys
    map(&:key)
  end

  # Makes all of these throttles refuse requests until they get drained, see {Pecorino::TestAdapter#fill!}
  def fill!(**options, &block)
    raise ArgumentError, "There are no throttles to fill in this collection" if empty?
    first.adapter.fill!(key: self, **options, &block)
  end

  # Makes all of these throttles accept requests again, see {Pecorino::TestAdapter#drain!}
  #
  # @return [void]
  def drain!
    raise ArgumentError, "There are no throttles to drain in this collection" if empty?
    first.adapter.drain!(key: self)
  end

  # @return [Pecorino::TestThrottles] the throttles which are in both
  def &(other)
    self.class.new(@throttles & other.to_a)
  end

  # @return [Pecorino::TestThrottles] the throttles which are not in the other one
  def -(other)
    self.class.new(@throttles - other.to_a)
  end

  # @return [Pecorino::TestThrottles] the throttles which are in any of the two
  def |(other)
    self.class.new(@throttles | other.to_a)
  end

  # @return [Integer]
  def size
    @throttles.size
  end
  alias_method :length, :size

  # @return [Boolean]
  def empty?
    @throttles.empty?
  end

  # Two collections are equal if they contain the same throttles, in any order
  def ==(other)
    other.is_a?(self.class) && other.keys.sort == keys.sort
  end

  def inspect
    "#<#{self.class} [#{keys.map(&:inspect).join(", ")}]>"
  end
end
