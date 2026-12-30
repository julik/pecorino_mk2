# frozen_string_literal: true

# @api private
class Pecorino::TestAssertions::Increments
  TOLERANCE = 0.000001

  def initialize(adapter, key: nil, requested: nil, times: nil)
    @adapter = adapter
    @subject = Pecorino::TestAssertions::Subject.new(adapter, key)
    @requested = requested
    @times = times
    @period = "during this test"
  end

  def during
    last_number = @adapter.last_event_number
    @period = "in the block"
    yield.tap { @events = @adapter.events(after: last_number) }
  end

  def expected?
    @subject.all? do |subject|
      matching = accepted.select { |event| subject.match?(event.key) && (@requested.nil? || (event.n_tokens - @requested).abs <= TOLERANCE) }
      @times ? matching.length == @times : matching.any?
    end
  end

  def refuted?
    none? && !@subject.unknown?
  end

  def failure_message
    return @subject.unknown_message if @subject.unknown?
    expectation = "Expected #{@subject.name} to be incremented"
    expectation += " #{format_times(@times)}" if @times
    expectation += " by #{(@times.nil? || @times == 1) ? "a call" : "calls"} requesting #{format_tokens(@requested)}" if @requested
    reality = none? ? "it was not" : "the accepted calls requested #{format_calls(accepted)}"
    ["#{expectation} #{@period}, but #{reality}.", *reasons, *usage].join("\n")
  end

  def failure_message_when_negated
    return @subject.unknown_message if @subject.unknown?
    ["Expected #{@subject.name} not to be incremented #{@period}, but the accepted calls requested #{format_calls(accepted)}.", *usage].join("\n")
  end

  private

  def none?
    accepted.empty?
  end

  def events
    @events ||= @adapter.events
  end

  def accepted
    own(:accepted)
  end

  def own(type)
    events.select { |event| event.type == type && @subject.match?(event.key) }
  end

  def reasons
    [
      ("It refused #{format_calls(own(:refused))} because there was no room, so nothing was added." if own(:refused).any?),
      ("It was found to be blocked #{format_times(own(:blocked).length)}, and nothing gets added while it is." if own(:blocked).any?),
      @subject.suggestion(events.map(&:key).uniq)
    ].compact
  end

  def usage
    return ["No throttles were used #{@period}."] if events.empty?
    ["Throttles used #{@period}:"] + Pecorino::TestAssertions::Usage.new(@adapter, events).lines
  end

  def format_calls(events)
    Pecorino::TestAssertions::Usage.format_calls(events)
  end

  def format_tokens(n_tokens)
    Pecorino::TestAssertions::Usage.format_tokens(n_tokens)
  end

  def format_times(count)
    Pecorino::TestAssertions::Usage.format_times(count)
  end
end
