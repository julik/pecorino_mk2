# frozen_string_literal: true

# Repeats something until it should get refused
#
# @api private
class Pecorino::TestAssertions::Limit
  attr_reader :failure_message

  def initialize(adapter, n_times, key: nil)
    raise ArgumentError, "The number of calls must be a non-negative Integer, but it was #{n_times.inspect}" unless n_times.is_a?(Integer) && n_times >= 0
    @adapter = adapter
    @n_times = n_times
    @subject = Pecorino::TestAssertions::Subject.new(adapter, key)
  end

  def reached?(&block)
    # Otherwise the bucket would leak while we are at it, and let more calls through
    @adapter.with_stopped_time do
      @n_times.times do |n|
        next unless refused?(&block)
        return fail_with("but call #{n + 1} already was.")
      end
      refused?(&block) || fail_with("but call #{@n_times + 1} was let through as well.")
    end
  end

  private

  def refused?
    last_number = @adapter.last_event_number
    yield
    refused_after?(last_number)
  rescue
    raise unless refused_after?(last_number) # The application may raise its own error for a refused call
    true
  end

  def refused_after?(number)
    @adapter.events(after: number).any? { |event| [:refused, :blocked].include?(event.type) && @subject.match?(event.key) }
  end

  def overflowed?
    @adapter.events.any? { |event| event.type == :overflowed && @subject.match?(event.key) }
  end

  def fail_with(reality)
    @failure_message = @subject.unknown_message if @subject.unknown?
    return false if @failure_message

    times = Pecorino::TestAssertions::Usage.format_times(@n_times)
    usage = Pecorino::TestAssertions::Usage.new(@adapter, @adapter.events).lines
    usage = usage.any? ? ["Throttles used during this test:", *usage] : ["No throttles were used during this test."]
    hint = "`LeakyBucket#fillup` never refuses, check for `full?` in `test_pecorino.throttles_touched` instead." if overflowed?
    @failure_message = ["Expected #{@subject.name} to accept the call #{times} and to refuse the next one, #{reality}", *hint, *usage].join("\n")
    false
  end
end
