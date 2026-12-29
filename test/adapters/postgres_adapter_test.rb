# frozen_string_literal: true

require_relative "../test_helper"
require_relative "adapter_test_methods"

class PostgresAdapterTest < ActiveSupport::TestCase
  include AdapterTestMethods

  setup { create_postgres_database_if_none }
  teardown { truncate_test_tables }

  def self.establish_connection(**options)
    ActiveRecord::Base.establish_connection(
      adapter: "postgresql",
      connect_timeout: 2,
      **options
    )
  end

  def create_adapter
    Pecorino::Adapters::PostgresAdapter.new(ActiveRecord::Base)
  end

  SEED_DB_NAME = -> { "pecorino_tests_%s" % Random.new(Minitest.seed).hex(4) }

  def create_postgres_database_if_none
    self.class.establish_connection(encoding: "unicode", database: SEED_DB_NAME.call)
    ActiveRecord::Base.connection_pool.with_connection { |connection| connection.execute("SELECT 1 FROM pecorino_leaky_buckets") }
  rescue ActiveRecord::NoDatabaseError, ActiveRecord::ConnectionNotEstablished
    create_postgres_database
    retry
  rescue ActiveRecord::StatementInvalid
    retained_adapter = adapter # the schema define block is run via instance_exec so it does not retain scope
    ActiveRecord::Schema.define(version: 1) do |via_definer|
      retained_adapter.create_tables(via_definer)
    end
    retry
  end

  def create_postgres_database
    ActiveRecord::Migration.verbose = false
    self.class.establish_connection(database: "postgres")
    ActiveRecord::Base.connection_pool.with_connection { |connection| connection.create_database(SEED_DB_NAME.call, charset: :unicode) }
    ActiveRecord::Base.connection.close
    self.class.establish_connection(encoding: "unicode", database: SEED_DB_NAME.call)
  end

  def truncate_test_tables
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      connection.execute("TRUNCATE TABLE pecorino_leaky_buckets")
      connection.execute("TRUNCATE TABLE pecorino_blocks")
    end
  end

  def test_create_tables
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        connection.execute("DROP TABLE pecorino_leaky_buckets")
        connection.execute("DROP TABLE pecorino_blocks")
      end
      # The adapter has to be in a variable as the schema definition is scoped to the migrator, not self
      retained_adapter = create_adapter # the schema define block is run via instance_exec so it does not retain scope
      ActiveRecord::Schema.define(version: 1) do |via_definer|
        retained_adapter.create_tables(via_definer)
      end
    end
    assert true
  end

  def test_conditional_fillup_inside_an_open_transaction
    ActiveRecord::Base.transaction do
      _, _, did_accept = adapter.add_tokens_conditionally(key: random_key, capacity: 1, leak_rate: 1, n_tokens: 1)
      assert did_accept
    end
  end

  def test_concurrent_conditional_fillups_accept_no_more_than_capacity
    key = random_key
    ActiveRecord::Base.connection_pool.disconnect!
    readers = 4.times.map do
      reader, writer = IO.pipe
      fork do
        reader.close
        self.class.establish_connection(encoding: "unicode", database: SEED_DB_NAME.call)
        n_accepted = 30.times.count do
          adapter.add_tokens_conditionally(key: key, capacity: 50, leak_rate: 0.0001, n_tokens: 1).last
        end
        writer.write(n_accepted.to_s)
        writer.close
      ensure
        exit!(0) # Do not run the Minitest hooks of the parent
      end
      writer.close
      reader
    end
    n_accepted_per_process = readers.map { |reader| Integer(reader.read) }
    Process.waitall

    assert_equal 50, n_accepted_per_process.sum
  end

  Minitest.after_run do
    ActiveRecord::Base.connection.close
    establish_connection(database: "postgres")
    ActiveRecord::Base.connection_pool.with_connection { |connection| connection.drop_database(SEED_DB_NAME.call) }
  end
end
