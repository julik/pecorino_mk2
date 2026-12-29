# frozen_string_literal: true

require_relative "../test_helper"
require_relative "database_adapter_test_methods"

module MysqlAdapterTestMethods
  include DatabaseAdapterTestMethods

  def adapter_class
    Pecorino::Adapters::MysqlAdapter
  end

  def test_keys_are_case_sensitive
    key = random_key
    adapter.add_tokens(key: key + "a", capacity: 1, leak_rate: 0.01, n_tokens: 1)
    level, _ = adapter.state(key: key + "A", capacity: 1, leak_rate: 0.01)
    assert_equal 0, level
  end

  def test_connection_time_zone_does_not_matter
    key = random_key
    model_class.connection_pool.with_connection do |connection|
      connection.execute("SET time_zone = '+05:00'")
      assert_in_delta Time.now + 60, adapter.set_block(key: key, block_for: 60), 1
      assert_in_delta Time.now + 60, adapter.blocked_until(key: key), 1
    ensure
      connection.execute("SET time_zone = '+00:00'")
    end
  end

  def test_pruning_does_not_deadlock_with_fillups
    keys = 5.times.map { random_key }
    in_processes do |adapter|
      40.times do |n|
        # These are deletable right away
        adapter.add_tokens_conditionally(key: keys[n % 5], capacity: 1, leak_rate: 1000, n_tokens: 1)
        adapter.set_block(key: keys[n % 5], block_for: 0.001)
        adapter.prune
      end
    end
  end
end

class MysqlAdapterWithTrilogyTest < ActiveSupport::TestCase
  include MysqlAdapterTestMethods

  def model_class
    TestDatabases.mysql_via_trilogy
  end
end

class MysqlAdapterWithMysql2Test < ActiveSupport::TestCase
  include MysqlAdapterTestMethods

  def model_class
    TestDatabases.mysql_via_mysql2
  end
end
