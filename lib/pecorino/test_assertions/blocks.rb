# frozen_string_literal: true

# @api private
class Pecorino::TestAssertions::Blocks
  TOLERANCE = 1 # Rails cuts off the fraction of the second when travelling

  def initialize(adapter, key: nil, block_for: nil)
    @subject = Pecorino::TestAssertions::Subject.new(adapter, key)
    @block_for = block_for&.to_f
    @remaining = adapter.remaining_blocks
    @used_keys = adapter.events.map(&:key).uniq
  end

  def expected?
    @subject.all? do |subject|
      own.any? do |key, remaining|
        subject.match?(key) && (@block_for.nil? || @block_for.between?(remaining.begin - TOLERANCE, remaining.end + TOLERANCE))
      end
    end
  end

  def refuted?
    none? && !@subject.unknown?
  end

  def failure_message
    return @subject.unknown_message if @subject.unknown?
    expectation = "Expected #{@subject.name} to be throttled#{" for #{format_seconds(@block_for)}" if @block_for}"
    reality = if none?
      "it is not blocked"
    elsif @block_for
      "it is blocked for #{own.values.map { |remaining| format_seconds(remaining.begin) }.join(", ")}"
    else
      "some of them are not"
    end
    hint = "It was used, but only becomes blocked once `request` finds no room for the tokens. `able_to_accept?` does not block. A `LeakyBucket` never does, check for `full?` in `test_pecorino.throttles_touched` instead." if none? && @used_keys.any? { |key| @subject.match?(key) }
    ["#{expectation}, but #{reality}.", hint, @subject.suggestion(@remaining.keys), *blocks_in_effect].compact.join("\n")
  end

  def failure_message_when_negated
    return @subject.unknown_message if @subject.unknown?
    ["Expected #{@subject.name} not to be throttled, but it is.", *blocks_in_effect].join("\n")
  end

  private

  def none?
    own.empty?
  end

  def own
    @remaining.select { |key, _remaining| @subject.match?(key) }
  end

  def blocks_in_effect
    return ["No throttles are blocked."] if @remaining.empty?
    ["Blocked throttles:"] + @remaining.map { |key, remaining| "  #{key.inspect}: for #{format_seconds(remaining.begin)}" }
  end

  def format_seconds(seconds)
    "#{seconds.round(1).to_s.delete_suffix(".0")} seconds"
  end
end
