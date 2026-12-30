# frozen_string_literal: true

# Assertions about what your application did with its throttles. They work with Minitest and with RSpec, where you also get
# {RSpecMatchers}. All of them need the test adapter, and raise with `use_real_pecorino!`.
#
# The `key:` can be a String (which has to match exactly), a Regexp, a {Pecorino::Throttle} or a {Pecorino::LeakyBucket}.
# If you omit it any throttle will do.
module Pecorino::TestAssertions
  # Asserts that the throttle has accepted tokens. It does not matter whether they have leaked out since. Calls which got refused do not
  # count. {Pecorino::LeakyBucket#fillup} always counts with the amount requested, also if the bucket overflows or was full already.
  # A call with a negative amount is not an increment, and does not undo one.
  #
  # @example
  #   assert_throttle_incremented(key: "login:127.0.0.1") { post "/login" }
  # @example When a call costs more than one token
  #   assert_throttle_incremented(key: "wallet", requested: 20) { wallet.withdraw(20) }
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, nil] the throttle
  # @param requested[Numeric, nil] how many tokens a single call has requested. Two calls with 10 tokens are not a call with 20.
  # @param times[Integer, nil] the exact number of calls, with that many tokens if `requested` is given
  # @yield if a block is given only the increments made in the block count, otherwise it is all of them since the test started or
  #   `test_pecorino.clear!` got called
  # @return [Object] the return value of the block
  def assert_throttle_incremented(key: nil, requested: nil, times: nil, &block)
    increments = Increments.new(test_pecorino, key: key, requested: requested, times: times)
    result = increments.during(&block) if block
    assert_pecorino(increments.expected?) { increments.failure_message }
    result
  end

  # The opposite of {#assert_throttle_incremented}
  #
  # @example
  #   refute_throttle_incremented { get "/" }
  # @param key[String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, nil] the throttle
  # @yield if a block is given only the increments made in the block count
  # @return [Object] the return value of the block
  def refute_throttle_incremented(key: nil, &block)
    increments = Increments.new(test_pecorino, key: key)
    result = increments.during(&block) if block
    assert_pecorino(increments.none?) { increments.failure_message_when_negated }
    result
  end

  # Asserts that the throttle is blocked at the moment
  #
  # @example
  #   assert_throttled(key: "login:127.0.0.1", block_for: 1.hour)
  # @param key[String, Regexp, Pecorino::Throttle, nil] the throttle
  # @param block_for[#to_f, nil] for how many more seconds, give or take one second. The time the test itself takes is accounted for.
  # @return [void]
  def assert_throttled(key: nil, block_for: nil)
    blocks = Blocks.new(test_pecorino, key: key, block_for: block_for)
    assert_pecorino(blocks.expected?) { blocks.failure_message }
  end

  # Asserts that the throttle is not blocked at the moment. It may still be full and refuse the next request.
  #
  # @param key[String, Regexp, Pecorino::Throttle, nil] the throttle
  # @return [void]
  def refute_throttled(key: nil)
    blocks = Blocks.new(test_pecorino, key: key)
    assert_pecorino(blocks.none?) { blocks.failure_message_when_negated }
  end

  # These are available in RSpec example groups
  module RSpecMatchers
    # @example
    #   expect { post "/login" }.to increment_throttle("login:127.0.0.1")
    #   expect { wallet.withdraw(20) }.to increment_throttle("wallet").requesting(20).once
    #   expect { get "/" }.not_to increment_throttle
    # @param key[String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, nil] the throttle
    def increment_throttle(key = nil)
      IncrementThrottle.new(test_pecorino, key)
    end

    # @example
    #   expect("login:127.0.0.1").to be_throttled.for(1.hour)
    def be_throttled
      BeThrottled.new(test_pecorino)
    end
  end

  # Finds out which throttle is meant, and describes what has happened to the others
  #
  # @api private
  class Subject
    def initialize(adapter, key)
      @key = key
      unless key.nil? || key.is_a?(String) || key.is_a?(Symbol) || key.is_a?(Regexp) || key.respond_to?(:key)
        raise ArgumentError, "key must be a String, a Regexp or a throttle, but it was #{key.inspect}"
      end
      if (own_adapter = key.instance_variable_get(:@adapter)) && !own_adapter.equal?(adapter)
        raise ArgumentError, "#{name} was created with an explicit adapter: and does not use test_pecorino"
      end
    end

    def match?(key)
      case @key
      when nil then true
      when Regexp then @key.match?(key)
      else exact_key == key
      end
    end

    def name
      case @key
      when nil then "any throttle"
      when Regexp then "a throttle matching #{@key.inspect}"
      else "throttle #{exact_key.inspect}"
      end
    end

    def suggestion(keys)
      return if @key.nil? || @key.is_a?(Regexp) || keys.any? { |key| match?(key) }
      similar = keys.find { |key| exact_key != "" && (key.include?(exact_key) || exact_key.include?(key)) }
      similar ||= DidYouMean::SpellChecker.new(dictionary: keys).correct(exact_key).first if defined?(DidYouMean::SpellChecker)
      "Did you mean #{similar.inspect}?" if similar
    end

    private

    def exact_key
      Pecorino::TestAdapter.key_of(@key)
    end
  end

  # @api private
  class Increments
    TOLERANCE = 0.000001

    def initialize(adapter, key: nil, requested: nil, times: nil)
      @adapter = adapter
      @subject = Subject.new(adapter, key)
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

  # @api private
  class Blocks
    TOLERANCE = 1 # Rails cuts off the fraction of the second when travelling

    def initialize(adapter, key: nil, block_for: nil)
      @subject = Subject.new(adapter, key)
      @block_for = block_for&.to_f
      @remaining = adapter.remaining_blocks
      @used_keys = adapter.events.map(&:key).uniq
    end

    def expected?
      own.any? { |_key, remaining| @block_for.nil? || @block_for.between?(remaining.begin - TOLERANCE, remaining.end + TOLERANCE) }
    end

    def none?
      own.empty?
    end

    def failure_message
      expectation = "Expected #{@subject.name} to be throttled#{" for #{format_seconds(@block_for)}" if @block_for}"
      reality = none? ? "it is not blocked" : "it is blocked for #{own.values.map { |remaining| format_seconds(remaining.begin) }.join(", ")}"
      hint = "It was used, but only becomes blocked once `request` finds no room for the tokens. `able_to_accept?` does not block." if none? && @used_keys.any? { |key| @subject.match?(key) }
      ["#{expectation}, but #{reality}.", hint, @subject.suggestion(@remaining.keys), *blocks_in_effect].compact.join("\n")
    end

    def failure_message_when_negated
      ["Expected #{@subject.name} not to be throttled, but it is.", *blocks_in_effect].join("\n")
    end

    private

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

  # @api private
  class IncrementThrottle
    def initialize(adapter, key)
      @adapter = adapter
      @key = key
      @options = {}
    end

    def requesting(n_tokens)
      @options[:requested] = n_tokens
      self
    end

    def times(count)
      @options[:times] = count
      self
    end

    def once
      times(1)
    end

    def matches?(block)
      run(block).expected?
    end

    def does_not_match?(block)
      raise ArgumentError, "`not_to increment_throttle` can't be used with requesting() or times()" if @options.any?
      run(block).none?
    end

    def supports_block_expectations?
      true
    end

    def supports_value_expectations?
      false
    end

    def description
      "increment #{Subject.new(@adapter, @key).name}"
    end

    def failure_message
      @increments.failure_message
    end

    def failure_message_when_negated
      @increments.failure_message_when_negated
    end

    private

    def run(block)
      @increments = Increments.new(@adapter, key: @key, **@options)
      @increments.during(&block)
      @increments
    end
  end

  # @api private
  class BeThrottled
    def initialize(adapter)
      @adapter = adapter
    end

    def for(duration)
      @block_for = duration
      self
    end

    def matches?(key)
      blocks(key).expected?
    end

    def does_not_match?(key)
      raise ArgumentError, "`not_to be_throttled` can't be used with for()" if @block_for
      blocks(key).none?
    end

    def description
      "be throttled"
    end

    def failure_message
      @blocks.failure_message
    end

    def failure_message_when_negated
      @blocks.failure_message_when_negated
    end

    private

    def blocks(key)
      raise ArgumentError, "Expected the throttle or its key, but it was nil" if key.nil?
      @blocks = Blocks.new(@adapter, key: key, block_for: @block_for)
    end
  end

  private

  def assert_pecorino(success, &message)
    if defined?(RSpec::Core::ExampleGroup) && defined?(RSpec::Expectations) && is_a?(RSpec::Core::ExampleGroup)
      RSpec::Expectations.fail_with(message.call) unless success
    else
      assert(success, success ? nil : message.call)
    end
    nil
  end
end
