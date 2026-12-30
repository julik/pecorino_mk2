# frozen_string_literal: true

require_relative "test_helper"
require "active_support/testing/time_helpers"

class CachedThrottleTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::TimeHelpers

  def adapter
    @adapter ||= Pecorino::Adapters::MemoryAdapter.new
  end

  test "caches results of request! and correctly raises Throttled until the block is lifted" do
    store = ActiveSupport::Cache::MemoryStore.new
    throttle = Pecorino::Throttle.new(key: Random.uuid, capacity: 2, over_time: 1, block_for: 10, adapter: adapter)
    cached_throttle = Pecorino::CachedThrottle.new(store, throttle)

    state1 = cached_throttle.request!
    state2 = cached_throttle.request!
    ex = assert_raises(Pecorino::Throttle::Throttled) do
      cached_throttle.request!
    end

    assert_kind_of Pecorino::Throttle::State, state1
    assert_kind_of Pecorino::Throttle::State, state2

    assert_equal throttle, ex.throttle

    # Delete the method on the actual throttle as it should not be called anymore until the block is lifted
    class << throttle
      undef :request!
    end
    assert_raises(Pecorino::Throttle::Throttled) do
      cached_throttle.request!
    end
  end

  test "caches results of able_to_accept? until the block is lifted" do
    store = ActiveSupport::Cache::MemoryStore.new
    throttle = Pecorino::Throttle.new(key: Random.uuid, capacity: 2, over_time: 1, block_for: 10, adapter: adapter)
    cached_throttle = Pecorino::CachedThrottle.new(store, throttle)

    cached_throttle.request(1)
    cached_throttle.request(1)
    cached_throttle.request(1)

    refute cached_throttle.able_to_accept?(1)

    # Delete the method on the actual throttle as it should not be called anymore until the block is lifted
    class << throttle
      undef :able_to_accept?
    end

    refute cached_throttle.able_to_accept?(1)
  end

  test "caches results of request() and correctly returns cached state until the block is lifted" do
    store = ActiveSupport::Cache::MemoryStore.new
    throttle = Pecorino::Throttle.new(key: Random.uuid, capacity: 2, over_time: 1, block_for: 10, adapter: adapter)
    cached_throttle = Pecorino::CachedThrottle.new(store, throttle)

    state1 = cached_throttle.request(1)
    state2 = cached_throttle.request(1)
    state3 = cached_throttle.request(3)

    assert_kind_of Pecorino::Throttle::State, state1
    assert_kind_of Pecorino::Throttle::State, state2
    assert_kind_of Pecorino::Throttle::State, state3
    assert_predicate state3, :blocked?

    # Delete the method on the actual throttle as it should not be called anymore until the block is lifted
    class << throttle
      undef :request
    end
    state_from_cache = cached_throttle.request(1)
    assert_kind_of Pecorino::Throttle::State, state_from_cache
    assert_predicate state_from_cache, :blocked?
  end

  test "state returns the state of the throttle and caches it if there is a block" do
    store = ActiveSupport::Cache::MemoryStore.new
    throttle = Pecorino::Throttle.new(key: Random.uuid, capacity: 1, over_time: 1, block_for: 10, adapter: adapter)
    cached_throttle = Pecorino::CachedThrottle.new(store, throttle)

    assert_silent { refute_predicate cached_throttle.state, :blocked? }

    # Block the throttle past the cache
    2.times { throttle.request }
    assert_predicate cached_throttle.state, :blocked?

    # Delete the method on the actual throttle as it should not be called anymore until the block is lifted
    class << throttle
      undef :state
    end
    assert_silent { assert_predicate cached_throttle.state, :blocked? }
  end

  test "returns the key of the contained throttle" do
    store = ActiveSupport::Cache::MemoryStore.new
    throttle = Pecorino::Throttle.new(key: Random.uuid, capacity: 2, over_time: 1, block_for: 10, adapter: adapter)
    cached_throttle = Pecorino::CachedThrottle.new(store, throttle)
    assert_equal cached_throttle.key, throttle.key
  end

  test "does not run block in throttled() until the block is lifted" do
    store = ActiveSupport::Cache::MemoryStore.new
    throttle = Pecorino::Throttle.new(key: Random.uuid, capacity: 2, over_time: 1, block_for: 10, adapter: adapter)
    cached_throttle = Pecorino::CachedThrottle.new(store, throttle)

    assert_equal 123, cached_throttle.throttled { 123 }
    assert_equal 234, cached_throttle.throttled { 234 }
    assert_nil cached_throttle.throttled { 345 }

    # Delete the method on the actual throttle as it should not be called anymore until the block is lifted
    class << throttle
      undef :throttled
    end

    assert_nil cached_throttle.throttled { 345 }
  end

  test "removes the block from the cache once it is lifted" do
    [ActiveSupport::Cache::MemoryStore.new, ActiveSupport::Cache::MemoryStore.new(expires_in: 1.week)].each do |store|
      throttle = Pecorino::Throttle.new(key: Random.uuid, capacity: 1, over_time: 1, block_for: 10, adapter: adapter)
      cached_throttle = Pecorino::CachedThrottle.new(store, throttle)
      2.times { cached_throttle.request }

      cache_key = "pecorino-cached-throttle-state-#{throttle.key}"
      travel(8) { assert store.exist?(cache_key) }
      travel(11) { refute store.exist?(cache_key) }
    end
  end

  test "does not cache a block which has already been lifted" do
    raise_before = ActiveSupport::Cache::Store.raise_on_invalid_cache_expiration_time
    ActiveSupport::Cache::Store.raise_on_invalid_cache_expiration_time = true # Default for new Rails applications
    store = ActiveSupport::Cache::MemoryStore.new
    throttle = Pecorino::Throttle.new(key: Random.uuid, capacity: 1, over_time: 1, adapter: adapter)
    throttle.define_singleton_method(:request) { |_n| Pecorino::Throttle::State.new(Time.now - 1) }

    refute_predicate Pecorino::CachedThrottle.new(store, throttle).request, :blocked?
    refute store.exist?("pecorino-cached-throttle-state-#{throttle.key}")
  ensure
    ActiveSupport::Cache::Store.raise_on_invalid_cache_expiration_time = raise_before
  end
end
