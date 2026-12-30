# frozen_string_literal: true

# @api private
class Pecorino::TestAssertions::BeThrottled
  def initialize(adapter)
    @adapter = adapter
  end

  def for(duration)
    @block_for = duration
    self
  end

  def matches?(key)
    blocks(key).expected?
  end

  def does_not_match?(key)
    raise ArgumentError, "`not_to be_throttled` can't be used with for()" if @block_for
    blocks(key).refuted?
  end

  def description
    "be throttled"
  end

  def failure_message
    @blocks.failure_message
  end

  def failure_message_when_negated
    @blocks.failure_message_when_negated
  end

  private

  def blocks(key)
    raise ArgumentError, "Expected the throttle or its key, but it was nil" if key.nil?
    @blocks = Pecorino::TestAssertions::Blocks.new(@adapter, key: key, block_for: @block_for)
  end
end
