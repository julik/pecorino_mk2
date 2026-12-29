# frozen_string_literal: true

require_relative "../test_helper"
require_relative "adapter_test_methods"
require_relative "concurrency_test_methods"
require_relative "../support/test_databases"
require "redis"

class RedisAdapterTest < ActiveSupport::TestCase
  include AdapterTestMethods
  include ConcurrencyTestMethods

  KEY_PREFIX = "pecorino-test-#{SecureRandom.hex(4)}"

  teardown { delete_created_keys }

  def create_adapter
    Pecorino::Adapters::RedisAdapter.new(new_redis, key_prefix: KEY_PREFIX)
  end

  def delete_created_keys
    redis = new_redis
    keys = redis.keys("#{KEY_PREFIX}*")
    redis.del(keys) if keys.any?
  end

  def new_redis
    Redis.new(url: TestDatabases::REDIS_URL)
  end
end
