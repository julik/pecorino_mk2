# frozen_string_literal: true

require_relative "base_adapter"

# Contains everything the SQL adapters have in common. A subclass furnishes the SQL statements for its
# database as constants, and a schema file with bare SQL in `lib/pecorino/schema`
class Pecorino::Adapters::DatabaseAdapter < Pecorino::Adapters::BaseAdapter
  SCHEMA_DIR = File.expand_path("../schema", __dir__)
  TRANSACTION_ISOLATION = :read_committed

  # @param model_class[Class] the ActiveRecord class whose connection pool is going to be used
  def initialize(model_class)
    @model_class = model_class
  end

  def state(key:, capacity:, leak_rate:)
    # The `level` of the bucket is what got stored at `last_touched_at` time, and we can
    # extrapolate from it to see how many tokens have leaked out since `last_touched_at` -
    # we don't need to UPDATE the value in the bucket here
    params = {key: key.to_s, capacity: capacity.to_f, leak_rate: leak_rate.to_f}
    level = with_connection { |c| c.select_value(sql(self.class::STATE_SQL, params)) }

    # No row means no such bucket exists, so we assume the bucket is empty
    level = level.to_f
    [level, capacity - level < 0.01]
  end

  def add_tokens(key:, capacity:, leak_rate:, n_tokens:)
    level, at_capacity, _ = update_bucket(key, capacity, leak_rate) do |level_before|
      (level_before + n_tokens.to_f).clamp(0.0, capacity.to_f)
    end
    [level, at_capacity]
  end

  def add_tokens_conditionally(key:, capacity:, leak_rate:, n_tokens:)
    update_bucket(key, capacity, leak_rate) do |level_before|
      level_after = level_before + n_tokens.to_f
      [level_after, 0.0].max if level_after <= capacity
    end
  end

  # Returns the SQL which creates the Pecorino tables and indexes. It can also be fed to the console client
  # of your database.
  #
  # @return [String]
  def schema_sql
    File.read(File.join(SCHEMA_DIR, self.class::SCHEMA_FILENAME))
  end

  # Creates the tables, or removes them if the migration is being rolled back.
  def create_tables(active_record_schema)
    active_record_schema.reversible do |direction|
      direction.up { schema_statements.each { |statement| active_record_schema.execute(statement) } }
      direction.down do
        active_record_schema.execute("DROP TABLE pecorino_blocks")
        active_record_schema.execute("DROP TABLE pecorino_leaky_buckets")
      end
    end
  end

  def prune
    with_connection do |c|
      c.execute(sql(self.class::PRUNE_BLOCKS_SQL))
      c.execute(sql(self.class::PRUNE_BUCKETS_SQL))
    end
  end

  private

  # Locks the bucket, yields the level it has leaked to and stores the level returned from the block. If the block
  # returns nil the fillup is rejected. There is nothing to store then, as the bucket just continues to leak.
  def update_bucket(key, capacity, leak_rate)
    params = {
      key: key.to_s,
      leak_rate: leak_rate.to_f,
      # Take double the time it takes the bucket to empty under normal circumstances
      # until the bucket may be deleted.
      delete_after_s: (capacity.to_f / leak_rate.to_f) * 2.0
    }
    transaction do |c|
      # The row can get pruned between the INSERT and the SELECT, so we might have to go again
      bucket = nil
      until bucket
        c.execute(sql(self.class::ENSURE_BUCKET_SQL, params))
        bucket = c.select_one(sql(self.class::LOCK_BUCKET_SQL, params))
      end

      level_before = bucket.fetch("level_after_leak").to_f
      level_after = yield(level_before)
      if level_after
        # Reuse the timestamp the leak was computed at. If we were to take a new one the tokens leaking
        # between the two statements would get lost, and a busy bucket would leak too slowly
        c.execute(sql(self.class::STORE_LEVEL_SQL, params.merge(level: level_after, touched_at: bucket.fetch("touched_at"))))
      end

      level = level_after || level_before
      [level, level >= capacity, !level_after.nil?]
    end
  end

  def schema_statements
    schema_sql.split(/;\s*$/).map(&:strip).reject(&:empty?)
  end

  def sql(statement, params = {})
    @model_class.sanitize_sql_array([statement, params])
  end

  # The AR query cache will see our queries as repeats and will not call into the database,
  # thus the clock would be frozen between calls. We don't want that here.
  # See https://stackoverflow.com/questions/73184531/why-would-postgres-clock-timestamp-freeze-inside-a-rails-unit-test
  def with_connection
    @model_class.connection_pool.with_connection do |connection|
      connection.uncached { yield(connection) }
    end
  end

  def transaction
    with_connection do |connection|
      # Isolation can only be set on the outermost transaction, and the caller may have opened one already
      isolation = self.class::TRANSACTION_ISOLATION unless connection.transaction_open?
      connection.transaction(isolation: isolation) { yield(connection) }
    end
  end
end
