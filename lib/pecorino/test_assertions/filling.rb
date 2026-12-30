# frozen_string_literal: true

# Checks whether a throttle got full at some point. This gets recorded with every fillup and disregards what has leaked out because
# the test takes time - otherwise 5 calls would practically never fill a bucket with the capacity of 5.
#
# @api private
class Pecorino::TestAssertions::Filling
  def initialize(adapter, key:)
    @adapter = adapter
    @subject = Pecorino::TestAssertions::Subject.new(adapter, key)
    @period = "during this test"
  end

  def during
    last_number = @adapter.last_event_number
    @period = "in the block"
    yield.tap { @events = @adapter.events(after: last_number) }
  end

  def expected?
    @subject.all? { |subject| accepted.any? { |event| subject.match?(event.key) && event.filled } }
  end

  def refuted?
    accepted.none?(&:filled) && !@subject.unknown?
  end

  def failure_message
    return @subject.unknown_message if @subject.unknown?
    ["Expected #{@subject.name} to fill up #{@period}, but it did not.", *highest_levels, *reason, *usage].join("\n")
  end

  def failure_message_when_negated
    return @subject.unknown_message if @subject.unknown?
    ["Expected #{@subject.name} not to fill up #{@period}, but it did.", *usage].join("\n")
  end

  private

  def events
    @events ||= @adapter.events
  end

  def accepted
    events.select { |event| event.type == :accepted && @subject.match?(event.key) }
  end

  def highest_levels
    accepted.reject(&:filled).group_by(&:key).map do |key, events|
      level, capacity = [events.map(&:level).max, @adapter.capacity_of(key)].map { |n| Pecorino::TestAssertions::Usage.format_number(n) }
      "The highest level of #{key.inspect} was #{level} of #{capacity}."
    end
  end

  def reason
    return if accepted.any?
    "Nothing was added to it. A request which gets refused, or finds a block, does not fill anything." if events.any? { |event| @subject.match?(event.key) }
  end

  def usage
    return ["No throttles were used #{@period}."] if events.empty?
    ["Throttles used #{@period}:"] + Pecorino::TestAssertions::Usage.new(@adapter, events).lines
  end
end
