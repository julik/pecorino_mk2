# frozen_string_literal: true

# @api private
class Pecorino::TestAssertions::FillThrottle
  def initialize(adapter, key)
    @adapter = adapter
    @key = key
  end

  def matches?(block)
    run(block).expected?
  end

  def does_not_match?(block)
    run(block).refuted?
  end

  def supports_block_expectations?
    true
  end

  def supports_value_expectations?
    false
  end

  def description
    "fill #{Pecorino::TestAssertions::Subject.new(@adapter, @key).name}"
  end

  def failure_message
    @filling.failure_message
  end

  def failure_message_when_negated
    @filling.failure_message_when_negated
  end

  private

  def run(block)
    @filling = Pecorino::TestAssertions::Filling.new(@adapter, key: @key)
    @filling.during(&block)
    @filling
  end
end
