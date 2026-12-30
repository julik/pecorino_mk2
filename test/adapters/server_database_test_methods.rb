# frozen_string_literal: true

require_relative "database_adapter_test_methods"

# The conformance tests for databases which have row locks
module ServerDatabaseTestMethods
  include DatabaseAdapterTestMethods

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

  def test_prune_skips_locked_rows
    # Delete most of the table, since the query planner might opt for a full scan then
    locked_key, *expired_keys = 50.times.map { random_key }
    [locked_key, *expired_keys].each do |key|
      adapter.add_tokens(key: key, capacity: 1, leak_rate: 1000, n_tokens: 1)
      adapter.set_block(key: key, block_for: 0.001)
    end
    sleep 0.1

    locked, may_release = Queue.new, Queue.new
    locker = Thread.new do
      model_class.transaction do
        connection = model_class.connection_pool.lease_connection
        tables.each { |table| connection.execute("SELECT * FROM #{table} WHERE #{connection.quote_column_name("key")} = '#{locked_key}' FOR UPDATE") }
        locked << true
        may_release.pop
      end
    end
    locked.pop
    Timeout.timeout(5) { adapter.prune }

    tables.each do |table|
      assert_includes keys_in(table), locked_key
      assert_empty keys_in(table) & expired_keys
    end

    may_release << true
    locker.join
    adapter.prune
    tables.each { |table| refute_includes keys_in(table), locked_key }
  ensure
    may_release&.push(true)
    locker&.join
  end

  def test_prune_removes_more_rows_than_fit_in_a_batch
    now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S")
    model_class.connection_pool.with_connection do |connection|
      connection.execute("DELETE FROM pecorino_blocks")
      rows = 2500.times.map { "('#{random_key}', '#{now}')" }
      connection.execute("INSERT INTO pecorino_blocks (#{connection.quote_column_name("key")}, blocked_until) VALUES #{rows.join(",")}")
    end
    sleep 1
    adapter.prune
    assert_empty keys_in("pecorino_blocks")
  end

  def tables
    %w[pecorino_leaky_buckets pecorino_blocks]
  end

  def keys_in(table)
    model_class.connection_pool.with_connection { |c| c.select_all("SELECT * FROM #{table}").map { |row| row.fetch("key") } }
  end
end
