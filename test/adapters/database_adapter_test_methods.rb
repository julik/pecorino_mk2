# frozen_string_literal: true

require_relative "adapter_test_methods"
require_relative "concurrency_test_methods"
require_relative "../support/test_databases"

# The conformance tests for adapters which use an SQL database. Overload `model_class` in addition
# to `create_adapter`
module DatabaseAdapterTestMethods
  include AdapterTestMethods
  include ConcurrencyTestMethods

  def setup
    super
    migrate(:up) unless tables_exist?
  end

  def create_adapter
    adapter_class.new(model_class)
  end

  def migrate(direction)
    adapter_for_migration = create_adapter
    migration_class = Class.new(ActiveRecord::Migration::Current) do
      define_method(:change) { adapter_for_migration.create_tables(self) }
    end
    model_class.connection_pool.with_connection do |connection|
      ActiveRecord::Migration.suppress_messages { migration_class.new.exec_migration(connection, direction) }
      connection.schema_cache.clear!
    end
  end

  def tables_exist?
    model_class.connection_pool.with_connection do |connection|
      connection.table_exists?("pecorino_leaky_buckets") && connection.table_exists?("pecorino_blocks")
    end
  end

  def test_adapter_is_detected_from_the_main_database
    ActiveRecord::Base.establish_connection(model_class.connection_db_config.configuration_hash)
    assert_instance_of adapter_class, Pecorino.adapter
  ensure
    ActiveRecord::Base.remove_connection
  end

  def test_create_tables_is_reversible
    migrate(:down)
    refute_predicate self, :tables_exist?
    migrate(:up)
    assert_predicate self, :tables_exist?
  end

  def test_schema_survives_a_dump_to_schema_rb
    dump = StringIO.new
    pool = model_class.connection_pool
    ActiveRecord::SchemaDumper.dump(pool, dump)
    refute_includes dump.string, "Could not dump table"

    # ActiveRecord::Schema.define always uses ActiveRecord::Base, so apply the contents of the block ourselves
    migrate(:down)
    body = dump.string[/ActiveRecord::Schema.*?do\n(.+)^end/m, 1]
    pool.with_connection { |connection| connection.instance_eval(body) }

    _, _, did_accept = adapter.add_tokens_conditionally(key: random_key, capacity: 1, leak_rate: 1, n_tokens: 1)
    assert did_accept
    assert_kind_of Time, adapter.set_block(key: random_key, block_for: 1)
  ensure
    migrate(:down)
    migrate(:up)
  end

  def test_prune_removes_expired_rows
    adapter.prune
    expired_key, live_key = random_key, random_key
    adapter.add_tokens(key: expired_key, capacity: 1, leak_rate: 20, n_tokens: 1) # Deletable after 0.1s
    adapter.set_block(key: expired_key, block_for: 0.1)
    adapter.add_tokens(key: live_key, capacity: 1, leak_rate: 0.01, n_tokens: 1)
    adapter.set_block(key: live_key, block_for: 60)
    sleep 0.3
    adapter.prune

    %w[pecorino_leaky_buckets pecorino_blocks].each do |table|
      keys = model_class.connection_pool.with_connection { |c| c.select_all("SELECT * FROM #{table}").map { |row| row.fetch("key") } }
      assert_includes keys, live_key
      refute_includes keys, expired_key
    end
  end

  def test_long_block_does_not_get_shortened
    key = random_key
    adapter.set_block(key: key, block_for: 60)
    adapter.set_block(key: key, block_for: 1)
    assert_in_delta Time.now + 60, adapter.blocked_until(key: key), 1
  end

  def test_reservations_work_inside_an_open_transaction
    options = {key: random_key, capacity: 2, leak_rate: 0.01}
    throttle = Pecorino::Throttle.new(adapter: adapter, **options)
    model_class.transaction do
      throttle.reserve!
      throttle.reserve!(&:cancel)
    end
    level, _ = adapter.state(**options)
    assert_in_delta 1, level, 0.1

    model_class.transaction do
      throttle.reserve!
      raise ActiveRecord::Rollback
    end
    level, _ = adapter.state(**options)
    assert_in_delta 1, level, 0.1
  end

  def test_fillups_work_inside_an_open_transaction
    key = random_key
    model_class.transaction do
      _, _, did_accept = adapter.add_tokens_conditionally(key: key, capacity: 1, leak_rate: 0.01, n_tokens: 1)
      assert did_accept
      raise ActiveRecord::Rollback
    end
    level, _ = adapter.state(key: key, capacity: 1, leak_rate: 0.01)
    assert_equal 0, level # The fillup has to share the fate of the surrounding transaction
  end
end
