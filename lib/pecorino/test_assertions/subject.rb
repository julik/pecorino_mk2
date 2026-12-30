# frozen_string_literal: true

# Finds out which throttle is meant, and describes what has happened to the others
#
# @api private
class Pecorino::TestAssertions::Subject
  def initialize(adapter, key)
    @adapter = adapter
    @key = key
    unless key.nil? || key.is_a?(String) || key.is_a?(Symbol) || key.is_a?(Regexp) || key.is_a?(Pecorino::TestThrottles) || key.respond_to?(:key)
      raise ArgumentError, "key must be a String, a Regexp, a throttle or throttles, but it was #{key.inspect}"
    end
    if (own_adapter = key.instance_variable_get(:@adapter)) && !own_adapter.equal?(adapter)
      raise ArgumentError, "#{name} was created with an explicit adapter: and does not use test_pecorino"
    end
  end

  def match?(key)
    case @key
    when nil then true
    when Regexp then @key.match?(key)
    when Pecorino::TestThrottles then @key.any? { |throttle| throttle.key == key }
    else exact_key == key
    end
  end

  def name
    case @key
    when nil then "any throttle"
    when Regexp then "a throttle matching #{@key.inspect}"
    when Pecorino::TestThrottles then @key.empty? ? "throttles from an empty collection" : "throttles #{@key.keys.map(&:inspect).join(", ")}"
    else "throttle #{exact_key.inspect}"
    end
  end

  # Every throttle of a collection has to match, but for a Regexp one of them is enough
  def all?
    parts = @key.is_a?(Pecorino::TestThrottles) ? @key.map { |throttle| self.class.new(@adapter, throttle) } : [self]
    parts.any? && parts.all? { |part| yield(part) }
  end

  # A misspelled key never matches, and then checking that nothing has happened to the throttle would always succeed. So it has to match
  # something that was used in the test, inside or outside of the block. A throttle or a handle can't be misspelled.
  def unknown?
    return false unless @key.is_a?(String) || @key.is_a?(Symbol) || @key.is_a?(Regexp)
    @adapter.events.none? { |event| match?(event.key) }
  end

  def unknown_message
    events = @adapter.events
    usage = Pecorino::TestAssertions::Usage.new(@adapter, events).lines
    [
      "There was no #{name.delete_prefix("a ")} during this test, so there is nothing to check. Is there a typo in the key?",
      suggestion(events.map(&:key).uniq),
      *(usage.any? ? ["Throttles used during this test:", *usage] : ["No throttles were used during this test."])
    ].compact.join("\n")
  end

  def suggestion(keys)
    return if @key.nil? || @key.is_a?(Regexp) || @key.is_a?(Pecorino::TestThrottles) || keys.any? { |key| match?(key) }
    similar = keys.find { |key| exact_key != "" && (key.include?(exact_key) || exact_key.include?(key)) }
    similar ||= DidYouMean::SpellChecker.new(dictionary: keys).correct(exact_key).first if defined?(DidYouMean::SpellChecker)
    "Did you mean #{similar.inspect}?" if similar
  end

  private

  def exact_key
    Pecorino::TestAdapter.key_of(@key)
  end
end
