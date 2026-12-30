# frozen_string_literal: true

# If a test fails and there was a throttle refusing something, that may well be the reason - and quite a puzzle if all you see is a 429.
# The opposite puzzle is a `fill!` for a throttle which nothing uses, where the 429 never comes.
#
# @api private
module Pecorino::TestAssertions::FailureNote
  # Gets mixed into the failures of Minitest. This has to be a module, as parallel tests marshal the failures.
  module Message
    attr_writer :pecorino_note

    def message
      [super, @pecorino_note].join("\n\n")
    end
  end

  TRAVEL_HINT = "The block was about to end in less than a second. Rails cuts off the fraction when travelling, so if you wanted to arrive " \
    "at the end of it use `travel(duration, with_usec: true)`"
  private_constant :TRAVEL_HINT

  # @param message[String] what the test failed with. An assertion of ours may have said it all already.
  def self.for(adapter, message)
    notes = [*refusals(adapter, message), *unused_fills(adapter, message)]
    notes.join("\n") if notes.any?
  end

  def self.refusals(adapter, message)
    keys = adapter.events.select { |event| [:refused, :blocked].include?(event.type) }.map(&:key).uniq
    return if keys.empty?
    usage = Pecorino::TestAssertions::Usage.new(adapter, adapter.events.select { |event| keys.include?(event.key) })
    hint = TRAVEL_HINT if adapter.events.any? { |event| event.type == :blocked && event.barely }
    note = ["Pecorino has refused requests during this test:", *usage.lines] unless usage.lines.all? { |line| message.include?(line) }
    [*note, *hint]
  end
  private_class_method :refusals

  def self.unused_fills(adapter, message)
    fills = adapter.unused_fills
    return if fills.empty?
    usage = Pecorino::TestAssertions::Usage.new(adapter, adapter.events).lines
    [
      *fills.map { |subject| ["`fill!` had no effect on #{subject.name}, as nothing has used it since.", *subject.suggestion(adapter.events.map(&:key).uniq)].join(" ") }.uniq,
      *(unless message.match?(/^(Throttles used|No throttles were used) during this test/)
          usage.any? ? ["Throttles used during this test:", *usage] : ["No throttles were used during this test."]
        end)
    ]
  end
  private_class_method :unused_fills
end
