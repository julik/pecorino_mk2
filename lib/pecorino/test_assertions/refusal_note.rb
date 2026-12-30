# frozen_string_literal: true

# If a test fails and there was a throttle refusing something, that may well be the reason - and quite a puzzle if all you see is a 429
#
# @api private
module Pecorino::TestAssertions::RefusalNote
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
    keys = adapter.events.select { |event| [:refused, :blocked].include?(event.type) }.map(&:key).uniq
    return if keys.empty?
    usage = Pecorino::TestAssertions::Usage.new(adapter, adapter.events.select { |event| keys.include?(event.key) })
    hint = TRAVEL_HINT if adapter.events.any? { |event| event.type == :blocked && event.barely }
    note = ["Pecorino has refused requests during this test:", *usage.lines] unless usage.lines.all? { |line| message.include?(line) }
    [*note, *hint].join("\n") if note || hint
  end
end
