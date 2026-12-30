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
    last_number = @adapter.events.last&.number || 0
    @period = "in the block"
    yield.tap { @events = @adapter.events(after: last_number) }
  end

  def expected?
    matching = accepted.select { |event| @requested.nil? || (event.n_tokens - @requested).abs <= TOLERANCE }
    @times ? matching.length == @times : matching.any?
  end

  def none?
    accepted.empty?
  end

  def failure_message
    expectation = "Expected #{@subject.name} to be incremented"
    expectation += " #{format_times(@times)}" if @times
    expectation += " by #{(@times.nil? || @times == 1) ? "a call" : "calls"} requesting #{format_tokens(@requested)}" if @requested
    reality = none? ? "it was not" : "the accepted calls requested #{format_calls(accepted)}"
    ["#{expectation} #{@period}, but #{reality}.", *reasons, *usage].join("\n")
  end

  def failure_message_when_negated
    ["Expected #{@subject.name} not to be incremented #{@period}, but the accepted calls requested #{format_calls(accepted)}.", *usage].join("\n")
  end

  private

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
    ["Throttles used #{@period}:"] + events.group_by(&:key).map do |key, events_of_key|
      "  #{key.inspect}: #{summarize(events_of_key)}"
    end
  end

  def summarize(events)
    events.group_by(&:type).map do |type, matching|
      (type == :blocked) ? "found blocked #{format_times(matching.length)}" : "#{type} #{format_calls(matching)}"
    end.join("; ")
  end

  def format_calls(events)
    events.map { |event| format_tokens(event.n_tokens) }.tally.map { |tokens, count| "#{tokens} (#{format_times(count)})" }.join(", ")
  end

  def format_tokens(n_tokens)
    number = (n_tokens == n_tokens.to_i) ? n_tokens.to_i : n_tokens.to_f.round(6)
    "#{number} #{(number == 1) ? "token" : "tokens"}"
  end

  def format_times(count)
    (count == 1) ? "once" : "#{count} times"
  end
end
