# frozen_string_literal: true

# Describes what has happened to the throttles
#
# @api private
class Pecorino::TestAssertions::Usage
  def initialize(adapter, events)
    @adapter = adapter
    @events = events
  end

  def lines
    @events.group_by(&:key).map { |key, events| "  #{key.inspect}: #{summarize(events)}#{capacity(key, events)}#{filled(key, events)}" }
  end

  def self.format_calls(events)
    events.map { |event| format_tokens(event.n_tokens) }.tally.map { |tokens, count| "#{tokens} (#{format_times(count)})" }.join(", ")
  end

  def self.format_tokens(n_tokens)
    "#{format_number(n_tokens)} #{(n_tokens == 1) ? "token" : "tokens"}"
  end

  def self.format_number(number)
    (number == number.to_i) ? number.to_i : number.to_f.round(6)
  end

  def self.format_times(count)
    (count == 1) ? "once" : "#{count} times"
  end

  private

  def summarize(events)
    by_type = events.group_by(&:type)
    block_set = by_type.delete(:block_set)
    by_type.delete(:checked)
    return block_set ? "blocked using Pecorino::Block" : "only checked" if by_type.empty?
    by_type.map do |type, matching|
      case type
      when :blocked then "found blocked #{self.class.format_times(matching.length)}"
      when :overflowed then "overflowed #{self.class.format_times(matching.length)}"
      else "#{type} #{self.class.format_calls(matching)}"
      end
    end.join("; ")
  end

  def capacity(key, events)
    " - the capacity is #{self.class.format_number(@adapter.capacity_of(key))}" if events.any? { |event| event.type == :refused }
  end

  # Somebody who expects it to open because of `travel` will wonder
  def filled(key, events)
    " - filled until `drain!`" if @adapter.filled?(key) && events.any? { |event| [:refused, :blocked].include?(event.type) }
  end
end
