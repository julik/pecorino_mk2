# frozen_string_literal: true

require_relative "adapters/base_adapter"

# Keeps the throttles in memory, and allows the time to be controlled from tests. It uses `Time.now` and not the monotonic clock,
# so it follows `travel_to` and `freeze_time` from Rails, Timecop and anything else which replaces `Time.now`. On top of that it has
# its own controls, for when only the throttles should experience the passage of time.
#
# You normally get it from `test_pecorino` in your tests, see {Pecorino::TestHelper}
class Pecorino::TestAdapter < Pecorino::Adapters::BaseAdapter
  def initialize
    @mutex = Mutex.new # System tests run the application in a separate thread
    @offset = 0.0
    @frozen_at = nil
    @buckets = {}
    @blocks = {}
  end

  # Removes all leaky buckets and blocks
  #
  # @return [void]
  def clear!
    @mutex.synchronize do
      @buckets.clear
      @blocks.clear
    end
  end

  # Stops the time for the throttles, `Time.now` is not affected. Until `unfreeze_time!` gets called only `travel!` can move it.
  #
  # @return [void]
  def freeze_time!
    @mutex.synchronize { @frozen_at ||= Time.now.to_f }
  end

  # Makes the throttles follow `Time.now` again, including the time that has passed while they were frozen
  #
  # @return [void]
  def unfreeze_time!
    @mutex.synchronize { @frozen_at = nil }
  end

  # Moves the time for the throttles, `Time.now` is not affected
  #
  # @param duration[#to_f] by how many seconds to move. Can be negative.
  # @return [void]
  def travel!(duration)
    @mutex.synchronize { @offset += duration.to_f }
  end

  def state(key:, capacity:, leak_rate:)
    @mutex.synchronize do
      level = level_after_leak(key, leak_rate, now)
      [level, level >= capacity]
    end
  end

  def add_tokens(key:, capacity:, leak_rate:, n_tokens:)
    @mutex.synchronize do
      t = now
      level = (level_after_leak(key, leak_rate, t) + n_tokens).clamp(0.0, capacity.to_f)
      store_level(key, level, leak_rate, t)
      [level, level >= capacity]
    end
  end

  def add_tokens_conditionally(key:, capacity:, leak_rate:, n_tokens:)
    @mutex.synchronize do
      t = now
      level_before = level_after_leak(key, leak_rate, t)
      level = [level_before + n_tokens, 0.0].max
      return [level_before, level_before >= capacity, false] if level > capacity

      store_level(key, level, leak_rate, t)
      [level, level >= capacity, true]
    end
  end

  def set_block(key:, block_for:)
    raise ArgumentError, "block_for must be positive" unless block_for > 0
    @mutex.synchronize { @blocks[key] = now + block_for.to_f }
    Time.now + block_for.to_f
  end

  # The callers compare the result with `Time.now`, so it has to be relative to that and not to our own clock
  def blocked_until(key:)
    remaining = @mutex.synchronize { @blocks[key] && @blocks[key] - now }
    Time.now + remaining if remaining&.positive?
  end

  def prune
    @mutex.synchronize do
      t = now
      @blocks.delete_if { |_key, blocked_until| blocked_until < t }
      @buckets.delete_if { |_key, (_level, _last_touched_at, empty_at)| empty_at < t }
    end
  end

  private

  def now
    (@frozen_at || Time.now.to_f) + @offset
  end

  def level_after_leak(key, leak_rate, t)
    level, last_touched_at = @buckets.fetch(key) { return 0.0 }
    elapsed = [t - last_touched_at, 0.0].max # Time may go backwards, and the bucket must not fill up from that
    [level - (elapsed * leak_rate), 0.0].max
  end

  def store_level(key, level, leak_rate, t)
    @buckets[key] = [level, t, t + (level / leak_rate)]
  end
end
