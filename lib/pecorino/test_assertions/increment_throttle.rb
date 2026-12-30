# frozen_string_literal: true

# @api private
class Pecorino::TestAssertions::IncrementThrottle
  def initialize(adapter, key)
    @adapter = adapter
    @key = key
    @options = {}
  end

  def requesting(n_tokens)
    @options[:requested] = n_tokens
    self
  end

  def times(count)
    @options[:times] = count
    self
  end

  def once
    times(1)
  end

  def matches?(block)
    raise ArgumentError, "`increment_any_throttles` only works with `not_to`. Use `increment_throttle` with a key instead" if @key.nil?
    run(block).expected?
  end

  def does_not_match?(block)
    raise ArgumentError, "`not_to increment_throttle` can't be used with requesting() or times()" if @options.any?
    run(block).refuted?
  end

  def supports_block_expectations?
    true
  end

  def supports_value_expectations?
    false
  end

  def description
    "increment #{Pecorino::TestAssertions::Subject.new(@adapter, @key).name}"
  end

  def failure_message
    @increments.failure_message
  end

  def failure_message_when_negated
    @increments.failure_message_when_negated
  end

  private

  def run(block)
    @increments = Pecorino::TestAssertions::Increments.new(@adapter, key: @key, **@options)
    @increments.during(&block)
    @increments
  end
end
