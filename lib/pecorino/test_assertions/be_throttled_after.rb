# frozen_string_literal: true

# @api private
class Pecorino::TestAssertions::BeThrottledAfter
  def initialize(adapter, n_times, key: nil)
    @n_times = n_times
    @limit = Pecorino::TestAssertions::Limit.new(adapter, n_times, key: key)
  end

  def matches?(block)
    @limit.reached?(&block)
  end

  def does_not_match?(_block)
    raise ArgumentError, "`not_to be_throttled_after` is ambiguous, check for the correct limit instead"
  end

  def supports_block_expectations?
    true
  end

  def supports_value_expectations?
    false
  end

  def description
    "be throttled after #{Pecorino::TestAssertions::Usage.format_times(@n_times)}"
  end

  def failure_message
    @limit.failure_message
  end
end
