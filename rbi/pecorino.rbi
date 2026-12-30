# typed: strong
module Pecorino
  VERSION = T.let("1.0.0", T.untyped)

  # Deletes stale leaky buckets and blocks which have expired. Run this method regularly to
  # avoid accumulating too many unused rows in your tables.
  # 
  # _@return_ — void
  sig { returns(T.untyped) }
  def self.prune!; end

  # sord warn - ActiveRecord::SchemaMigration wasn't able to be resolved to a constant in this project
  # Creates the tables and indexes needed for Pecorino, using the SQL from `lib/pecorino/schema`. Call this from your migrations like so:
  # 
  #     class CreatePecorinoTables < ActiveRecord::Migration[8.1]
  #       def change
  #         Pecorino.create_tables(self)
  #       end
  #     end
  # 
  # _@param_ `active_record_schema` — the migration through which we will create the tables
  # 
  # _@return_ — void
  sig { params(active_record_schema: ActiveRecord::SchemaMigration).returns(T.untyped) }
  def self.create_tables(active_record_schema); end

  # Allows assignment of an adapter for storing throttles. Normally this would be a subclass of `Pecorino::Adapters::BaseAdapter`, but
  # you can assign anything you like. Set this in an initializer. By default Pecorino will use the adapter configured from your main
  # database, but you can also create a separate database for it - or use Redis or memory storage.
  # 
  # _@param_ `adapter`
  sig { params(adapter: Pecorino::Adapters::BaseAdapter).returns(Pecorino::Adapters::BaseAdapter) }
  def self.adapter=(adapter); end

  # Returns the currently configured adapter, or the default adapter from the main database
  sig { returns(Pecorino::Adapters::BaseAdapter) }
  def self.adapter; end

  # Returns the database implementation for setting the values atomically. Since the implementation
  # differs per database, this method will return a different adapter depending on which database is
  # being used.
  sig { returns(Pecorino::Adapters::BaseAdapter) }
  def self.default_adapter_from_main_database; end

  module Adapters
    # An adapter allows Pecorino throttles, leaky buckets and other
    # resources to interface with a data storage backend - a database, usually.
    class BaseAdapter
      # Returns the state of a leaky bucket. The state should be a tuple of two
      # values: the current level (Float) and whether the bucket is now at capacity (Boolean)
      # 
      # _@param_ `key` — the key of the leaky bucket
      # 
      # _@param_ `capacity` — the capacity of the leaky bucket to limit to
      # 
      # _@param_ `leak_rate` — how many tokens leak out of the bucket per second
      sig { params(key: String, capacity: Float, leak_rate: Float).returns(T::Array[T.untyped]) }
      def state(key:, capacity:, leak_rate:); end

      # Adds tokens to the leaky bucket. The return value is a tuple of two
      # values: the current level (Float) and whether the bucket is now at capacity (Boolean)
      # 
      # _@param_ `key` — the key of the leaky bucket
      # 
      # _@param_ `capacity` — the capacity of the leaky bucket to limit to
      # 
      # _@param_ `leak_rate` — how many tokens leak out of the bucket per second
      # 
      # _@param_ `n_tokens` — how many tokens to add
      sig do
        params(
          key: String,
          capacity: Float,
          leak_rate: Float,
          n_tokens: Float
        ).returns(T::Array[T.untyped])
      end
      def add_tokens(key:, capacity:, leak_rate:, n_tokens:); end

      # Adds tokens to the leaky bucket conditionally. If there is capacity, the tokens will
      # be added. If there isn't - the fillup will be rejected. The return value is a triplet of
      # the current level (Float), whether the bucket is now at capacity (Boolean)
      # and whether the fillup was accepted (Boolean)
      # 
      # _@param_ `key` — the key of the leaky bucket
      # 
      # _@param_ `capacity` — the capacity of the leaky bucket to limit to
      # 
      # _@param_ `leak_rate` — how many tokens leak out of the bucket per second
      # 
      # _@param_ `n_tokens` — how many tokens to add
      sig do
        params(
          key: String,
          capacity: Float,
          leak_rate: Float,
          n_tokens: Float
        ).returns(T::Array[T.untyped])
      end
      def add_tokens_conditionally(key:, capacity:, leak_rate:, n_tokens:); end

      # sord duck - #to_f looks like a duck type, replacing with untyped
      # sord warn - "Active Support Duration" does not appear to be a type
      # sord omit - no YARD return type given, using untyped
      # Sets a timed block for the given key - this is used when a throttle fires. The return value
      # is not defined - the call should always succeed.
      # 
      # _@param_ `key` — the key of the block
      # 
      # _@param_ `block_for` — the duration of the block, in seconds
      sig { params(key: String, block_for: T.any(T.untyped, SORD_ERROR_ActiveSupportDuration)).returns(T.untyped) }
      def set_block(key:, block_for:); end

      # sord omit - no YARD return type given, using untyped
      # Returns the time until which a block for a given key is in effect. If there is no block in
      # effect, the method should return `nil`. The return value is either a `Time` or `nil`
      # 
      # _@param_ `key` — the key of the block
      sig { params(key: String).returns(T.untyped) }
      def blocked_until(key:); end

      # Gets added to the keys {Pecorino::CachedThrottle} uses for its cache. The adapter can change it to make sure
      # that blocks cached earlier are not used anymore.
      sig { returns(T.nilable(String)) }
      def cache_namespace; end

      # Deletes leaky buckets which have an expiry value prior to now and throttle blocks which have
      # now lapsed
      sig { void }
      def prune; end

      # sord omit - no YARD type given for "active_record_schema", using untyped
      # sord omit - no YARD return type given, using untyped
      # Creates the database tables for Pecorino to operate, or initializes other
      # schema-like resources the adapter needs to operate
      sig { params(active_record_schema: T.untyped).returns(T.untyped) }
      def create_tables(active_record_schema); end
    end

    # Stores leaky buckets and blocks in MySQL. Works with both the `trilogy` and the `mysql2` driver.
    # 
    # There is no RETURNING in MySQL, so everything that writes has to do so in a transaction and
    # read the values back. All timestamps are in UTC regardless of the time zone of the connection.
    class MysqlAdapter < Pecorino::Adapters::DatabaseAdapter
      SCHEMA_FILENAME = T.let("mysql.sql", T.untyped)
      STATE_SQL = T.let(<<~SQL, T.untyped)
  SELECT
    LEAST(
      :capacity + 0.0,
      GREATEST(0.0, level - GREATEST(0.0, TIMESTAMPDIFF(MICROSECOND, last_touched_at, UTC_TIMESTAMP(6)) / 1e6) * :leak_rate)
    )
  FROM pecorino_leaky_buckets
  WHERE `key` = :key
SQL
      ENSURE_BUCKET_SQL = T.let(<<~SQL, T.untyped)
  INSERT INTO pecorino_leaky_buckets
    (`key`, last_touched_at, may_be_deleted_after, level)
  VALUES
    (:key, UTC_TIMESTAMP(6), UTC_TIMESTAMP(6) + INTERVAL :delete_after_s SECOND, 0.0)
  ON DUPLICATE KEY UPDATE level = level
SQL
      LOCK_BUCKET_SQL = T.let(<<~SQL, T.untyped)
  SELECT
    GREATEST(0.0, level - GREATEST(0.0, TIMESTAMPDIFF(MICROSECOND, last_touched_at, UTC_TIMESTAMP(6)) / 1e6) * :leak_rate) AS level_after_leak,
    CAST(UTC_TIMESTAMP(6) AS CHAR) AS touched_at -- a String, so that ActiveRecord does not touch the precision or the time zone
  FROM pecorino_leaky_buckets
  WHERE `key` = :key
  FOR UPDATE
SQL
      STORE_LEVEL_SQL = T.let(<<~SQL, T.untyped)
  UPDATE pecorino_leaky_buckets SET
    level = :level,
    last_touched_at = :touched_at,
    may_be_deleted_after = CAST(:touched_at AS DATETIME(6)) + INTERVAL :delete_after_s SECOND
  WHERE `key` = :key
SQL
      SET_BLOCK_SQL = T.let(<<~SQL, T.untyped)
  INSERT INTO pecorino_blocks
    (`key`, blocked_until)
  VALUES
    (:key, UTC_TIMESTAMP(6) + INTERVAL :block_for SECOND)
  ON DUPLICATE KEY UPDATE
    blocked_until = GREATEST(blocked_until, UTC_TIMESTAMP(6) + INTERVAL :block_for SECOND)
SQL
      LOCK_BLOCK_SQL = T.let(<<~SQL, T.untyped)
  SELECT TIMESTAMPDIFF(MICROSECOND, '1970-01-01', blocked_until) / 1e6
  FROM pecorino_blocks
  WHERE `key` = :key
  FOR UPDATE
SQL
      BLOCKED_UNTIL_SQL = T.let(<<~SQL, T.untyped)
  SELECT TIMESTAMPDIFF(MICROSECOND, '1970-01-01', blocked_until) / 1e6
  FROM pecorino_blocks
  WHERE `key` = :key AND blocked_until >= UTC_TIMESTAMP(6)
SQL
      EXPIRED_BLOCKS_SQL = T.let("SELECT `key` FROM pecorino_blocks WHERE blocked_until < UTC_TIMESTAMP(6) LIMIT 1000 FOR UPDATE SKIP LOCKED", T.untyped)
      EXPIRED_BUCKETS_SQL = T.let("SELECT `key` FROM pecorino_leaky_buckets WHERE may_be_deleted_after < UTC_TIMESTAMP(6) LIMIT 1000 FOR UPDATE SKIP LOCKED", T.untyped)
      MAX_DEADLOCK_RETRIES = T.let(10, T.untyped)
      SCHEMA_DIR = T.let(File.expand_path("../schema", __dir__), T.untyped)
      TRANSACTION_ISOLATION = T.let(:read_committed, T.untyped)

      # sord duck - #to_f looks like a duck type, replacing with untyped
      # sord warn - "Active Support Duration" does not appear to be a type
      # sord omit - no YARD return type given, using untyped
      sig { params(key: String, block_for: T.any(T.untyped, SORD_ERROR_ActiveSupportDuration)).returns(T.untyped) }
      def set_block(key:, block_for:); end

      # sord omit - no YARD return type given, using untyped
      sig { params(key: String).returns(T.untyped) }
      def blocked_until(key:); end

      # sord omit - no YARD return type given, using untyped
      # A DELETE by expiry locks the index on the expiry first and the row second. Fillups lock in reverse order, so the
      # two would deadlock. Skipping the rows which are in use means that pruning never has to wait for a lock.
      sig { returns(T.untyped) }
      def prune; end

      # sord omit - no YARD type given for "table_name", using untyped
      # sord omit - no YARD type given for "expired_keys_sql", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(table_name: T.untyped, expired_keys_sql: T.untyped).returns(T.untyped) }
      def delete_expired(table_name, expired_keys_sql); end

      # sord omit - no YARD return type given, using untyped
      # InnoDB may still deadlock if a row gets deleted and inserted again by multiple transactions at once, and expects us
      # to retry. If the caller has opened the transaction only they can do that, since all of it has been rolled back.
      sig { returns(T.untyped) }
      def transaction; end
    end

    # An adapter for storing Pecorino leaky buckets and blocks in Redis. It uses Lua
    # to enforce atomicity for leaky bucket operations
    class RedisAdapter < Pecorino::Adapters::BaseAdapter
      ADD_TOKENS_SCRIPT = T.let(RedisScript.new("add_tokens_conditionally.lua"), T.untyped)

      # sord omit - no YARD type given for "redis_connection_or_connection_pool", using untyped
      # sord omit - no YARD type given for "key_prefix:", using untyped
      sig { params(redis_connection_or_connection_pool: T.untyped, key_prefix: T.untyped).void }
      def initialize(redis_connection_or_connection_pool, key_prefix: "pecorino"); end

      # Returns the state of a leaky bucket. The state should be a tuple of two
      # values: the current level (Float) and whether the bucket is now at capacity (Boolean)
      sig { params(key: String, capacity: Float, leak_rate: Float).returns(T::Array[T.untyped]) }
      def state(key:, capacity:, leak_rate:); end

      # Adds tokens to the leaky bucket. The return value is a tuple of two
      # values: the current level (Float) and whether the bucket is now at capacity (Boolean)
      sig do
        params(
          key: String,
          capacity: Float,
          leak_rate: Float,
          n_tokens: Float
        ).returns(T::Array[T.untyped])
      end
      def add_tokens(key:, capacity:, leak_rate:, n_tokens:); end

      # Adds tokens to the leaky bucket conditionally. If there is capacity, the tokens will
      # be added. If there isn't - the fillup will be rejected. The return value is a triplet of
      # the current level (Float), whether the bucket is now at capacity (Boolean)
      # and whether the fillup was accepted (Boolean)
      sig do
        params(
          key: String,
          capacity: Float,
          leak_rate: Float,
          n_tokens: Float
        ).returns(T::Array[T.untyped])
      end
      def add_tokens_conditionally(key:, capacity:, leak_rate:, n_tokens:); end

      # sord duck - #to_f looks like a duck type, replacing with untyped
      # sord warn - "Active Support Duration" does not appear to be a type
      # sord omit - no YARD return type given, using untyped
      # Sets a timed block for the given key - this is used when a throttle fires. The return value
      # is not defined - the call should always succeed.
      sig { params(key: String, block_for: T.any(T.untyped, SORD_ERROR_ActiveSupportDuration)).returns(T.untyped) }
      def set_block(key:, block_for:); end

      # sord omit - no YARD return type given, using untyped
      # Returns the time until which a block for a given key is in effect. If there is no block in
      # effect, the method should return `nil`. The return value is either a `Time` or `nil`
      sig { params(key: String).returns(T.untyped) }
      def blocked_until(key:); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def with_redis; end

      class RedisScript
        # sord omit - no YARD type given for "script_filename", using untyped
        sig { params(script_filename: T.untyped).void }
        def initialize(script_filename); end

        # sord omit - no YARD type given for "redis", using untyped
        # sord omit - no YARD type given for "keys", using untyped
        # sord omit - no YARD type given for "argv", using untyped
        # sord omit - no YARD return type given, using untyped
        sig { params(redis: T.untyped, keys: T.untyped, argv: T.untyped).returns(T.untyped) }
        def load_and_eval(redis, keys, argv); end
      end
    end

    # A memory store for leaky buckets and blocks
    class MemoryAdapter
      sig { void }
      def initialize; end

      # sord omit - no YARD type given for "key:", using untyped
      # sord omit - no YARD type given for "capacity:", using untyped
      # sord omit - no YARD type given for "leak_rate:", using untyped
      # sord omit - no YARD return type given, using untyped
      # Returns the state of a leaky bucket. The state should be a tuple of two
      # values: the current level (Float) and whether the bucket is now at capacity (Boolean)
      sig { params(key: T.untyped, capacity: T.untyped, leak_rate: T.untyped).returns(T.untyped) }
      def state(key:, capacity:, leak_rate:); end

      # sord omit - no YARD type given for "key:", using untyped
      # sord omit - no YARD type given for "capacity:", using untyped
      # sord omit - no YARD type given for "leak_rate:", using untyped
      # sord omit - no YARD type given for "n_tokens:", using untyped
      # sord omit - no YARD return type given, using untyped
      # Adds tokens to the leaky bucket. The return value is a tuple of two
      # values: the current level (Float) and whether the bucket is now at capacity (Boolean)
      sig do
        params(
          key: T.untyped,
          capacity: T.untyped,
          leak_rate: T.untyped,
          n_tokens: T.untyped
        ).returns(T.untyped)
      end
      def add_tokens(key:, capacity:, leak_rate:, n_tokens:); end

      # sord omit - no YARD type given for "key:", using untyped
      # sord omit - no YARD type given for "capacity:", using untyped
      # sord omit - no YARD type given for "leak_rate:", using untyped
      # sord omit - no YARD type given for "n_tokens:", using untyped
      # sord omit - no YARD return type given, using untyped
      # Adds tokens to the leaky bucket conditionally. If there is capacity, the tokens will
      # be added. If there isn't - the fillup will be rejected. The return value is a triplet of
      # the current level (Float), whether the bucket is now at capacity (Boolean)
      # and whether the fillup was accepted (Boolean)
      sig do
        params(
          key: T.untyped,
          capacity: T.untyped,
          leak_rate: T.untyped,
          n_tokens: T.untyped
        ).returns(T.untyped)
      end
      def add_tokens_conditionally(key:, capacity:, leak_rate:, n_tokens:); end

      # sord omit - no YARD type given for "key:", using untyped
      # sord omit - no YARD type given for "block_for:", using untyped
      # sord omit - no YARD return type given, using untyped
      # Sets a timed block for the given key - this is used when a throttle fires. The return value
      # is not defined - the call should always succeed.
      sig { params(key: T.untyped, block_for: T.untyped).returns(T.untyped) }
      def set_block(key:, block_for:); end

      # sord omit - no YARD type given for "key:", using untyped
      # sord omit - no YARD return type given, using untyped
      # Returns the time until which a block for a given key is in effect. If there is no block in
      # effect, the method should return `nil`. The return value is either a `Time` or `nil`
      sig { params(key: T.untyped).returns(T.untyped) }
      def blocked_until(key:); end

      # sord omit - no YARD return type given, using untyped
      # Deletes leaky buckets which have an expiry value prior to now and throttle blocks which have
      # now lapsed
      sig { returns(T.untyped) }
      def prune; end

      # sord omit - no YARD type given for "active_record_schema", using untyped
      # sord omit - no YARD return type given, using untyped
      # No-op
      sig { params(active_record_schema: T.untyped).returns(T.untyped) }
      def create_tables(active_record_schema); end

      # sord omit - no YARD type given for "key", using untyped
      # sord omit - no YARD type given for "capacity", using untyped
      # sord omit - no YARD type given for "leak_rate", using untyped
      # sord omit - no YARD type given for "n_tokens", using untyped
      # sord omit - no YARD type given for "conditionally", using untyped
      # sord omit - no YARD return type given, using untyped
      sig do
        params(
          key: T.untyped,
          capacity: T.untyped,
          leak_rate: T.untyped,
          n_tokens: T.untyped,
          conditionally: T.untyped
        ).returns(T.untyped)
      end
      def add_tokens_with_lock(key, capacity, leak_rate, n_tokens, conditionally); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def get_mono_time; end

      # sord omit - no YARD type given for "min", using untyped
      # sord omit - no YARD type given for "value", using untyped
      # sord omit - no YARD type given for "max", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(min: T.untyped, value: T.untyped, max: T.untyped).returns(T.untyped) }
      def clamp(min, value, max); end

      class KeyedLock
        sig { void }
        def initialize; end

        # sord omit - no YARD type given for "key", using untyped
        # sord omit - no YARD return type given, using untyped
        sig { params(key: T.untyped).returns(T.untyped) }
        def lock(key); end

        # sord omit - no YARD type given for "key", using untyped
        # sord omit - no YARD return type given, using untyped
        sig { params(key: T.untyped).returns(T.untyped) }
        def unlock(key); end

        # sord omit - no YARD type given for "key", using untyped
        # sord omit - no YARD return type given, using untyped
        sig { params(key: T.untyped).returns(T.untyped) }
        def with(key); end
      end
    end

    # Stores leaky buckets and blocks in SQLite.
    # 
    # With a server database, it is really important to use the clock of the database itself so
    # that concurrent requests will see consistent bucket level calculations. Since SQLite is
    # actually in-process, there is no point using DB functions - and besides, SQLite reduces
    # the time precision to the nearest millisecond - and the calculations with timestamps are
    # obtuse. Therefore we can use the current time inside the Ruby VM - it doesn't matter all that
    # much but saves us on writing some gnarly SQL to have SQLite produce consistent precise timestamps.
    class SqliteAdapter < Pecorino::Adapters::DatabaseAdapter
      SCHEMA_FILENAME = T.let("sqlite.sql", T.untyped)
      TRANSACTION_ISOLATION = T.let(nil, T.untyped)
      STATE_SQL = T.let(<<~SQL, T.untyped)
  SELECT
    MIN(:capacity, MAX(0.0, level - MAX(0.0, :now_s - last_touched_at) * :leak_rate))
  FROM pecorino_leaky_buckets
  WHERE key = :key
SQL
      ENSURE_BUCKET_SQL = T.let(<<~SQL, T.untyped)
  INSERT INTO pecorino_leaky_buckets
    (key, last_touched_at, may_be_deleted_after, level)
  VALUES
    (:key, :now_s, :now_s + :delete_after_s, 0.0)
  ON CONFLICT (key) DO NOTHING
SQL
      LOCK_BUCKET_SQL = T.let(<<~SQL, T.untyped)
  SELECT
    MAX(0.0, level - MAX(0.0, :now_s - last_touched_at) * :leak_rate) AS level_after_leak,
    :now_s AS touched_at
  FROM pecorino_leaky_buckets
  WHERE key = :key
SQL
      STORE_LEVEL_SQL = T.let(<<~SQL, T.untyped)
  UPDATE pecorino_leaky_buckets SET
    level = :level,
    last_touched_at = :touched_at,
    may_be_deleted_after = :touched_at + :delete_after_s
  WHERE key = :key
SQL
      SET_BLOCK_SQL = T.let(<<~SQL, T.untyped)
  INSERT INTO pecorino_blocks AS t
    (key, blocked_until)
  VALUES
    (:key, :now_s + :block_for)
  ON CONFLICT (key) DO UPDATE SET
    blocked_until = MAX(EXCLUDED.blocked_until, t.blocked_until)
  RETURNING blocked_until
SQL
      BLOCKED_UNTIL_SQL = T.let(<<~SQL, T.untyped)
  SELECT blocked_until FROM pecorino_blocks WHERE key = :key AND blocked_until >= :now_s
SQL
      PRUNE_BLOCKS_SQL = T.let("DELETE FROM pecorino_blocks WHERE blocked_until < :now_s", T.untyped)
      PRUNE_BUCKETS_SQL = T.let("DELETE FROM pecorino_leaky_buckets WHERE may_be_deleted_after < :now_s", T.untyped)
      SCHEMA_DIR = T.let(File.expand_path("../schema", __dir__), T.untyped)

      # sord duck - #to_f looks like a duck type, replacing with untyped
      # sord warn - "Active Support Duration" does not appear to be a type
      # sord omit - no YARD return type given, using untyped
      sig { params(key: String, block_for: T.any(T.untyped, SORD_ERROR_ActiveSupportDuration)).returns(T.untyped) }
      def set_block(key:, block_for:); end

      # sord omit - no YARD return type given, using untyped
      sig { params(key: String).returns(T.untyped) }
      def blocked_until(key:); end

      # sord omit - no YARD type given for "statement", using untyped
      # sord omit - no YARD type given for "params", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(statement: T.untyped, params: T.untyped).returns(T.untyped) }
      def sql(statement, params = {}); end
    end

    # Contains everything the SQL adapters have in common. A subclass furnishes the SQL statements for its
    # database as constants, and a schema file with bare SQL in `lib/pecorino/schema`
    class DatabaseAdapter < Pecorino::Adapters::BaseAdapter
      SCHEMA_DIR = T.let(File.expand_path("../schema", __dir__), T.untyped)
      TRANSACTION_ISOLATION = T.let(:read_committed, T.untyped)

      # _@param_ `model_class` — the ActiveRecord class whose connection pool is going to be used
      sig { params(model_class: Class).void }
      def initialize(model_class); end

      sig { params(key: String, capacity: Float, leak_rate: Float).returns(T::Array[T.untyped]) }
      def state(key:, capacity:, leak_rate:); end

      sig do
        params(
          key: String,
          capacity: Float,
          leak_rate: Float,
          n_tokens: Float
        ).returns(T::Array[T.untyped])
      end
      def add_tokens(key:, capacity:, leak_rate:, n_tokens:); end

      sig do
        params(
          key: String,
          capacity: Float,
          leak_rate: Float,
          n_tokens: Float
        ).returns(T::Array[T.untyped])
      end
      def add_tokens_conditionally(key:, capacity:, leak_rate:, n_tokens:); end

      # Returns the SQL which creates the Pecorino tables and indexes. It can also be fed to the console client
      # of your database.
      sig { returns(String) }
      def schema_sql; end

      # sord omit - no YARD type given for "active_record_schema", using untyped
      # sord omit - no YARD return type given, using untyped
      # Creates the tables, or removes them if the migration is being rolled back.
      sig { params(active_record_schema: T.untyped).returns(T.untyped) }
      def create_tables(active_record_schema); end

      sig { void }
      def prune; end

      # sord omit - no YARD type given for "key", using untyped
      # sord omit - no YARD type given for "capacity", using untyped
      # sord omit - no YARD type given for "leak_rate", using untyped
      # sord omit - no YARD return type given, using untyped
      # Locks the bucket, yields the level it has leaked to and stores the level returned from the block. If the block
      # returns nil the fillup is rejected. There is nothing to store then, as the bucket just continues to leak.
      sig { params(key: T.untyped, capacity: T.untyped, leak_rate: T.untyped).returns(T.untyped) }
      def update_bucket(key, capacity, leak_rate); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def schema_statements; end

      # sord omit - no YARD type given for "statement", using untyped
      # sord omit - no YARD type given for "params", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(statement: T.untyped, params: T.untyped).returns(T.untyped) }
      def sql(statement, params = {}); end

      # sord omit - no YARD return type given, using untyped
      # The AR query cache will see our queries as repeats and will not call into the database,
      # thus the clock would be frozen between calls. We don't want that here.
      # See https://stackoverflow.com/questions/73184531/why-would-postgres-clock-timestamp-freeze-inside-a-rails-unit-test
      sig { returns(T.untyped) }
      def with_connection; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def transaction; end
    end

    # Stores leaky buckets and blocks in PostgreSQL
    class PostgresAdapter < Pecorino::Adapters::DatabaseAdapter
      SCHEMA_FILENAME = T.let("postgres.sql", T.untyped)
      STATE_SQL = T.let(<<~SQL, T.untyped)
  SELECT
    LEAST(
      :capacity,
      GREATEST(0.0, level - GREATEST(0.0, EXTRACT(EPOCH FROM (clock_timestamp() - last_touched_at))) * :leak_rate)
    )
  FROM pecorino_leaky_buckets
  WHERE key = :key
SQL
      ENSURE_BUCKET_SQL = T.let(<<~SQL, T.untyped)
  INSERT INTO pecorino_leaky_buckets
    (key, last_touched_at, may_be_deleted_after, level)
  VALUES
    (:key, clock_timestamp(), clock_timestamp() + ':delete_after_s seconds'::interval, 0.0)
  ON CONFLICT (key) DO NOTHING
SQL
      LOCK_BUCKET_SQL = T.let(<<~SQL, T.untyped)
  SELECT
    GREATEST(0.0, level - GREATEST(0.0, EXTRACT(EPOCH FROM (clock_timestamp() - last_touched_at))) * :leak_rate) AS level_after_leak,
    clock_timestamp()::text AS touched_at -- a String, so that ActiveRecord does not touch the precision or the time zone
  FROM pecorino_leaky_buckets
  WHERE key = :key
  FOR UPDATE
SQL
      STORE_LEVEL_SQL = T.let(<<~SQL, T.untyped)
  UPDATE pecorino_leaky_buckets SET
    level = :level,
    last_touched_at = :touched_at::timestamptz,
    may_be_deleted_after = :touched_at::timestamptz + ':delete_after_s seconds'::interval
  WHERE key = :key
SQL
      SET_BLOCK_SQL = T.let(<<~SQL, T.untyped)
  INSERT INTO pecorino_blocks AS t
    (key, blocked_until)
  VALUES
    (:key, clock_timestamp() + ':block_for seconds'::interval)
  ON CONFLICT (key) DO UPDATE SET
    blocked_until = GREATEST(EXCLUDED.blocked_until, t.blocked_until)
  RETURNING blocked_until
SQL
      BLOCKED_UNTIL_SQL = T.let(<<~SQL, T.untyped)
  SELECT blocked_until FROM pecorino_blocks WHERE key = :key AND blocked_until >= clock_timestamp()
SQL
      PRUNE_BLOCKS_SQL = T.let(<<~SQL, T.untyped)
  DELETE FROM pecorino_blocks WHERE key = ANY(ARRAY(
    SELECT key FROM pecorino_blocks WHERE blocked_until < clock_timestamp() LIMIT 1000 FOR UPDATE SKIP LOCKED
  ))
SQL
      PRUNE_BUCKETS_SQL = T.let(<<~SQL, T.untyped)
  DELETE FROM pecorino_leaky_buckets WHERE key = ANY(ARRAY(
    SELECT key FROM pecorino_leaky_buckets WHERE may_be_deleted_after < clock_timestamp() LIMIT 1000 FOR UPDATE SKIP LOCKED
  ))
SQL
      SCHEMA_DIR = T.let(File.expand_path("../schema", __dir__), T.untyped)
      TRANSACTION_ISOLATION = T.let(:read_committed, T.untyped)

      # sord duck - #to_f looks like a duck type, replacing with untyped
      # sord warn - "Active Support Duration" does not appear to be a type
      # sord omit - no YARD return type given, using untyped
      sig { params(key: String, block_for: T.any(T.untyped, SORD_ERROR_ActiveSupportDuration)).returns(T.untyped) }
      def set_block(key:, block_for:); end

      # sord omit - no YARD return type given, using untyped
      sig { params(key: String).returns(T.untyped) }
      def blocked_until(key:); end

      # sord omit - no YARD return type given, using untyped
      # Rows which are locked are in use, so there is no point in waiting for them
      sig { returns(T.untyped) }
      def prune; end
    end
  end

  # Provides access to Pecorino blocks - same blocks which get set when a throttle triggers. The blocks
  # are just keys in the data store which have an expiry value. This can be useful if you want to restrict
  # access to a resource for an arbitrary timespan.
  class Block
    # Sets a block for the given key. The block will also be seen by the Pecorino::Throttle with the same key
    # 
    # _@param_ `key` — the key to set the block for
    # 
    # _@param_ `block_for` — the number of seconds or a time interval to block for
    # 
    # _@param_ `adapter` — the adapter to set the value in.
    # 
    # _@return_ — the time when the block will be released
    sig { params(key: String, block_for: Float, adapter: Pecorino::Adapters::BaseAdapter).returns(Time) }
    def self.set!(key:, block_for:, adapter: Pecorino.adapter); end

    # Returns the time until a certain block is in effect
    # 
    # _@param_ `key` — the key to get the expiry time for
    # 
    # _@param_ `adapter` — the adapter to get the value from
    # 
    # _@return_ — the time when the block will be released
    sig { params(key: String, adapter: Pecorino::Adapters::BaseAdapter).returns(T.nilable(Time)) }
    def self.blocked_until(key:, adapter: Pecorino.adapter); end
  end

  class Railtie < Rails::Railtie
  end

  # Provides a throttle with a block based on the `LeakyBucket`. Once a bucket fills up,
  # a block will be installed and an exception will be raised. Once a block is set, no
  # checks will be done on the leaky bucket - any further requests will be refused until
  # the block is lifted. The block time can be arbitrarily higher or lower than the amount
  # of time it takes for the leaky bucket to leak out
  class Throttle
    # _@param_ `key` — the key for both the block record and the leaky bucket
    # 
    # _@param_ `block_for` — the number of seconds to block any further requests for. Defaults to time it takes the bucket to leak out to the level of 0
    # 
    # _@param_ `adapter` — a compatible adapter. If omitted, the throttle uses whatever `Pecorino.adapter` is at the time of the call.
    # 
    # _@param_ `leaky_bucket_options` — Options for {Pecorino::LeakyBucket.new}
    # 
    # _@see_ `Pecorino::LeakyBucket.new`
    sig do
      params(
        key: String,
        block_for: T.nilable(Numeric),
        adapter: T.nilable(Pecorino::Adapters::BaseAdapter),
        leaky_bucket_options: T.untyped
      ).void
    end
    def initialize(key:, block_for: nil, adapter: nil, **leaky_bucket_options); end

    # Tells whether the throttle will let this number of requests pass without raising
    # a Throttled. Note that this is not race-safe. Another request could overflow the bucket
    # after you call `able_to_accept?` but before you call `throttle!`. So before performing
    # the action you still need to call `throttle!`. You may still use `able_to_accept?` to
    # provide better UX to your users before they cause an action that would otherwise throttle.
    # 
    # _@param_ `n_tokens`
    sig { params(n_tokens: Float).returns(T::Boolean) }
    def able_to_accept?(n_tokens = 1); end

    # Returns the current state of the throttle, without registering a request. Note that a throttle which is not blocked
    # may still refuse the next request, use {#able_to_accept?} to find that out.
    sig { returns(State) }
    def state; end

    # Register that a request is being performed. Will raise Throttled
    # if there is a block in place for that throttle, or if the bucket cannot accept
    # this fillup and the block has just been installed as a result of this particular request.
    # 
    # The exception can be rescued later to provide a 429 response. This method is better
    # to use before performing the unit of work that the throttle is guarding:
    # 
    # If the method call returns it means that the request is not getting throttled.
    # 
    # _@param_ `n` — how many tokens to place into the bucket or remove from the bucket. May be fractional or negative.
    # 
    # _@return_ — the state of the throttle after filling up the leaky bucket / trying to pass the block
    # 
    # ```ruby
    # begin
    #   t.request!
    #   Note.create!(note_params)
    # rescue Pecorino::Throttle::Throttled => e
    #   [429, {"Retry-After" => e.retry_after.to_s}, []]
    # end
    # ```
    sig { params(n: Numeric).returns(State) }
    def request!(n = 1); end

    # Register that a request is being performed. Will not raise any exceptions but return
    # the time at which the block will be lifted if a block resulted from this request or
    # was already in effect. Can be used for registering actions which already took place,
    # but should result in subsequent actions being blocked.
    # 
    # _@param_ `n` — how many tokens to place into the bucket or remove from the bucket. May be fractional or negative.
    # 
    # _@return_ — the state of the throttle after the attempt to fill up the leaky bucket
    # 
    # ```ruby
    # if t.able_to_accept?
    #   Entry.create!(entry_params)
    #   t.request
    # end
    # ```
    sig { params(n: Numeric).returns(State) }
    def request(n = 1); end

    # Fillup the throttle with 1 request and then perform the passed block. This is useful to perform actions which should
    # be rate-limited - alerts, calls to external services and the like. If the call is allowed to proceed,
    # the passed block will be executed. If the throttle is in the blocked state or if the call puts the throttle in
    # the blocked state the block will not be executed
    # 
    # _@param_ `blk` — The block to run. Will only run if the throttle accepts the call.
    # 
    # _@return_ — the return value of the block if the block gets executed, or `nil` if the call got throttled
    # 
    # ```ruby
    # t.throttled { Slack.alert("Things are going wrong") }
    # ```
    sig { params(blk: T.untyped).returns(Object) }
    def throttled(&blk); end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def cache_namespace; end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def adapter; end

    # The key for that throttle. Each key defines a unique throttle based on either a given name or
    # discriminators. If there is a component you want to key your throttle by, include it in the
    # `key` keyword argument to the constructor, like `"t-ip-#{your_rails_request.ip}"`
    sig { returns(String) }
    attr_reader :key

    # The state represents a snapshot of the throttle state in time
    class State
      # sord omit - no YARD type given for "blocked_until", using untyped
      sig { params(blocked_until: T.untyped).void }
      def initialize(blocked_until); end

      # Tells whether this throttle still is in the blocked state.
      # If the `blocked_until` value lies in the past, the method will
      # return `false` - this is done so that the `State` can be cached.
      sig { returns(T::Boolean) }
      def blocked?; end

      sig { returns(Time) }
      attr_reader :blocked_until
    end

    # {Pecorino::Throttle} will raise this exception from `request!`. The exception can be used
    # to do matching, for setting appropriate response headers, and for distinguishing between
    # multiple different throttles.
    class Throttled < StandardError
      # sord omit - no YARD type given for "from_throttle", using untyped
      # sord omit - no YARD type given for "state", using untyped
      sig { params(from_throttle: T.untyped, state: T.untyped).void }
      def initialize(from_throttle, state); end

      # Returns the `retry_after` value in seconds, suitable for use in an HTTP header
      sig { returns(Integer) }
      def retry_after; end

      # Returns the throttle which raised the exception. Can be used to disambiguiate between
      # multiple Throttled exceptions when multiple throttles are applied in a layered fashion:
      # 
      # ```ruby
      # begin
      #   ip_addr_throttle.request!
      #   user_email_throttle.request!
      #   db_insert_throttle.request!(n_items_to_insert)
      # rescue Pecorino::Throttled => e
      #   deliver_notification(user) if e.throttle == user_email_throttle
      #   firewall.ban_ip(ip) if e.throttle == ip_addr_throttle
      # end
      # ```
      sig { returns(Throttle) }
      attr_reader :throttle

      # Returns the throttle state based on which the exception is getting raised. This can
      # be used for caching the exception, because the state can tell when the block will be
      # lifted. This can be used to shift the throttle verification into a faster layer of the
      # system (like a blocklist in a firewall) or caching the state in an upstream cache. A block
      # in Pecorino is set once and is active until expiry. If your service is under an attack
      # and you know that the call is blocked until a certain future time, the block can be
      # lifted up into a faster/cheaper storage destination, like Rails cache:
      # 
      # ```ruby
      # begin
      #   ip_addr_throttle.request!
      # rescue Pecorino::Throttled => e
      #   firewall.ban_ip(request.ip, ttl_seconds: e.state.retry_after)
      #   render :rate_limit_exceeded
      # end
      # ```
      # 
      # ```ruby
      # state = Rails.cache.read(ip_addr_throttle.key)
      # return render :rate_limit_exceeded if state && state.blocked? # No need to call Pecorino for this
      # 
      # begin
      #   ip_addr_throttle.request!
      # rescue Pecorino::Throttled => e
      #   Rails.cache.write(ip_addr_throttle.key, e.state, expires_in: (e.state.blocked_until - Time.now))
      #   render :rate_limit_exceeded
      # end
      # ```
      sig { returns(Throttle::State) }
      attr_reader :state
    end
  end

  # Gives every test its own, empty Pecorino which keeps the throttles in memory. Works with Minitest and with RSpec. If you use Rails
  # it gets included automatically, otherwise do it yourself:
  # 
  #     class Minitest::Test
  #       include Pecorino::TestHelper
  #     end
  # 
  #     RSpec.configure do |config|
  #       config.include Pecorino::TestHelper
  #     end
  # 
  # Inside of a test you can control it via `fake_pecorino`:
  # 
  #     test "allows another attempt after an hour" do
  #       post "/login"
  #       fake_pecorino.travel!(1.hour)
  #       post "/login"
  #     end
  # 
  # See {Pecorino::TestAssertions::Minitest} for the assertions and {Pecorino::TestAssertions::RSpec} for the RSpec matchers
  module TestHelper
    # sord omit - no YARD type given for "base", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(base: T.untyped).returns(T.untyped) }
    def self.included(base); end

    # Returns the Pecorino used in this test, for filling throttles, finding out which ones get used and controlling the time
    sig { returns(Pecorino::TestAdapter) }
    def fake_pecorino; end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def install_fake_pecorino; end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def uninstall_fake_pecorino; end

    module ClassMethods
      # Use the in-memory Pecorino for the tests in this class (or RSpec context), and everything nested in it. This is the default.
      sig { void }
      def use_fake_pecorino!; end

      # Use the Pecorino adapter of your application for the tests in this class (or RSpec context), and everything nested in it
      sig { void }
      def use_real_pecorino!; end
    end

    module MinitestHooks
      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def before_setup; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def after_teardown; end
    end
  end

  # This offers just the leaky bucket implementation with fill control, but without the timed lock.
  # It does not raise any exceptions, it just tracks the state of a leaky bucket in the database.
  # 
  # Leak rate is specified directly in tokens per second, instead of specifying the block period.
  # The bucket level is stored and returned as a Float which allows for finer-grained measurement,
  # but more importantly - makes testing from the outside easier.
  # 
  # Note that this implementation has a peculiar property: the bucket is only "full" once it overflows.
  # Due to a leak rate just a few microseconds after that moment the bucket is no longer going to be full
  # anymore as it will have leaked some tokens by then. This means that the information about whether a
  # bucket has become full or not gets returned in the bucket `State` struct right after the database
  # update gets executed, and if your code needs to make decisions based on that data it has to use
  # this returned state, not query the leaky bucket again. Specifically:
  # 
  #     state = bucket.fillup(1) # Record 1 request
  #     state.full? #=> true, this is timely information
  # 
  # ...is the correct way to perform the check. This, however, is not:
  # 
  #     bucket.fillup(1)
  #     bucket.state.full? #=> false, some time has passed after the topup and some tokens have already leaked
  # 
  # The storage use is one DB row per leaky bucket you need to manage (likely - one throttled entity such
  # as a combination of an IP address + the URL you need to procect). The `key` is an arbitrary string you provide.
  class LeakyBucket
    # sord duck - #to_f looks like a duck type, replacing with untyped
    # Creates a new LeakyBucket. The object controls 1 row in the database is
    # specific to the bucket key.
    # 
    # _@param_ `key` — the key for the bucket. The key also gets used to derive locking keys, so that operations on a particular bucket are always serialized.
    # 
    # _@param_ `leak_rate` — the leak rate of the bucket, in tokens per second. Either `leak_rate` or `over_time` can be used, but not both.
    # 
    # _@param_ `over_time` — over how many seconds the bucket will leak out to 0 tokens. The value is assumed to be the number of seconds - or a duration which returns the number of seconds from `to_f`. Either `leak_rate` or `over_time` can be used, but not both.
    # 
    # _@param_ `capacity` — how many tokens is the bucket capped at. Filling up the bucket using `fillup()` will add to that number, but the bucket contents will then be capped at this value. So with bucket_capacity set to 12 and a `fillup(14)` the bucket will reach the level of 12, and will then immediately start leaking again.
    # 
    # _@param_ `adapter` — a compatible adapter. If omitted, the bucket uses whatever `Pecorino.adapter` is at the time of the call.
    sig do
      params(
        key: String,
        capacity: Numeric,
        adapter: T.nilable(Pecorino::Adapters::BaseAdapter),
        leak_rate: T.nilable(Float),
        over_time: T.untyped
      ).void
    end
    def initialize(key:, capacity:, adapter: nil, leak_rate: nil, over_time: nil); end

    # Places `n` tokens in the bucket. If the bucket has less capacity than `n` tokens, the bucket will be filled to capacity.
    # If the bucket has less capacity than `n` tokens, it will be filled to capacity. If the bucket is already full
    # when the fillup is requested, the bucket stays at capacity.
    # 
    # Once tokens are placed, the bucket is set to expire within 2 times the time it would take it to leak to 0,
    # regardless of how many tokens get put in - since the amount of tokens put in the bucket will always be capped
    # to the `capacity:` value you pass to the constructor.
    # 
    # _@param_ `n_tokens` — How many tokens to fillup by
    # 
    # _@return_ — the state of the bucket after the operation
    sig { params(n_tokens: Float).returns(State) }
    def fillup(n_tokens); end

    # Places `n` tokens in the bucket. If the bucket has less capacity than `n` tokens, the fillup will be rejected.
    # This can be used for "exactly once" semantics or just more precise rate limiting. Note that if the bucket has
    # _exactly_ `n` tokens of capacity the fillup will be accepted.
    # 
    # Once tokens are placed, the bucket is set to expire within 2 times the time it would take it to leak to 0,
    # regardless of how many tokens get put in - since the amount of tokens put in the bucket will always be capped
    # to the `capacity:` value you pass to the constructor.
    # 
    # _@param_ `n_tokens` — How many tokens to fillup by
    # 
    # _@return_ — the state of the bucket after the operation and whether the operation succeeded
    # 
    # ```ruby
    # withdrawals = LeakyBuket.new(key: "wallet-#{user.id}", capacity: 200, over_time: 1.day)
    # if withdrawals.fillup_conditionally(amount_to_withdraw).accepted?
    #   user.wallet.withdraw(amount_to_withdraw)
    # else
    #   raise "You need to wait a bit before withdrawing more"
    # end
    # ```
    sig { params(n_tokens: Float).returns(ConditionalFillupResult) }
    def fillup_conditionally(n_tokens); end

    # Returns the current state of the bucket, containing the level and whether the bucket is full.
    # Calling this method will not perform any database writes.
    # 
    # _@return_ — the snapshotted state of the bucket at time of query
    sig { returns(State) }
    def state; end

    # Tells whether the bucket can accept the amount of tokens without overflowing.
    # Calling this method will not perform any database writes. Note that this call is
    # not race-safe - another caller may still overflow the bucket. Before performing
    # your action, you still need to call `fillup()` - but you can preemptively refuse
    # a request if you already know the bucket is full.
    # 
    # _@param_ `n_tokens`
    sig { params(n_tokens: Float).returns(T::Boolean) }
    def able_to_accept?(n_tokens); end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def adapter; end

    # sord omit - no YARD type given for :key, using untyped
    # The key (name) of the leaky bucket
    #   @return [String]
    sig { returns(T.untyped) }
    attr_reader :key

    # sord omit - no YARD type given for :leak_rate, using untyped
    # The leak rate (tokens per second) of the bucket
    #   @return [Float]
    sig { returns(T.untyped) }
    attr_reader :leak_rate

    # sord omit - no YARD type given for :capacity, using untyped
    # The capacity of the bucket in tokens
    #   @return [Float]
    sig { returns(T.untyped) }
    attr_reader :capacity

    # Returned from `.state` and `.fillup`
    class State
      # sord omit - no YARD type given for "level", using untyped
      # sord omit - no YARD type given for "is_full", using untyped
      sig { params(level: T.untyped, is_full: T.untyped).void }
      def initialize(level, is_full); end

      # Tells whether the bucket was detected to be full when the operation on
      # the LeakyBucket was performed.
      sig { returns(T::Boolean) }
      def full?; end

      # Returns the level of the bucket
      sig { returns(Float) }
      attr_reader :level
    end

    # Same as `State` but also communicates whether the write has been permitted or not. A conditional fillup
    # may refuse a write if it would make the bucket overflow
    class ConditionalFillupResult < Pecorino::LeakyBucket::State
      # sord omit - no YARD type given for "level", using untyped
      # sord omit - no YARD type given for "is_full", using untyped
      # sord omit - no YARD type given for "accepted", using untyped
      sig { params(level: T.untyped, is_full: T.untyped, accepted: T.untyped).void }
      def initialize(level, is_full, accepted); end

      # Tells whether the bucket did accept the requested fillup
      sig { returns(T::Boolean) }
      def accepted?; end
    end
  end

  # Keeps the throttles in memory, and allows the time to be controlled from tests. It follows `travel_to` and `freeze_time` from Rails,
  # Timecop and anything else which replaces `Time.now`. On top of that it has its own controls, for when only the throttles should
  # experience the passage of time.
  # 
  # When nothing replaces `Time.now` the wall clock is ignored, so leap seconds and NTP corrections do not affect your tests.
  # 
  # You normally get it from `fake_pecorino` in your tests, see {Pecorino::TestHelper}
  class TestAdapter < Pecorino::Adapters::BaseAdapter
    SECOND = T.let(1_000_000_000, T.untyped)
    CLOCK_RESOLUTION = T.let(1_000, T.untyped)
    CLOCK_SLACK = T.let(10_000, T.untyped)
    MAX_CLOCK_READ_DURATION = T.let(1_000_000, T.untyped)
    CLOCK_GETTIME = T.let(Process.instance_method(:clock_gettime), T.untyped)

    sig { void }
    def initialize; end

    # Removes all leaky buckets and blocks, and forgets what has happened so far
    sig { void }
    def clear!; end

    # Makes throttles refuse requests until you call `drain!`. Nothing else will make them accept a request: not the time your test takes,
    # not moving the time, and not a refund. This also applies to throttles which only get used later on, so there is no need to know
    # what they are.
    # 
    # _@param_ `key` — which throttles to fill. If omitted it will be all of them.
    # 
    # _@param_ `leaving` — how many tokens should still fit
    # 
    # _@param_ `refusals` — drain a throttle once it has refused this many times. Finding it blocked or full counts as well.
    # 
    # _@return_ — the return value of the block
    # 
    # ```ruby
    # fake_pecorino.fill!
    # fake_pecorino.fill!(key: /login/, leaving: 1)
    # fake_pecorino.fill!(key: "api", refusals: 2) # The 3rd attempt succeeds
    # ```
    sig { params(key: T.nilable(T.any(String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottle, Pecorino::TestThrottles)), leaving: Numeric, refusals: T.nilable(Integer)).returns(Object) }
    def fill!(key: nil, leaving: 0, refusals: nil); end

    # Empties throttles and lifts their blocks, so that they accept requests again. From then on they behave like they do in production.
    # 
    # _@param_ `key` — which throttles to drain. If omitted it will be all of them.
    sig { params(key: T.nilable(T.any(String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottle, Pecorino::TestThrottles))).void }
    def drain!(key: nil); end

    # Returns the throttles which got used, including those which only got checked with `able_to_accept?`
    # 
    # _@param_ `key` — only return the throttles which match
    # 
    # ```ruby
    # janes = fake_pecorino.throttles_touched { login_as "jane" }
    # bobs = fake_pecorino.throttles_touched { login_as "bob" }
    # assert_empty janes & bobs
    # ```
    sig { params(key: T.nilable(T.any(String, Regexp, Pecorino::Throttle))).returns(Pecorino::TestThrottles) }
    def throttles_touched(key: nil); end

    # Stops the time for the throttles, `Time.now` is not affected. Until `unfreeze_time!` gets called only `travel!` can move it.
    sig { void }
    def freeze_time!; end

    # Makes the throttles follow `Time.now` again, including the time that has passed while they were frozen
    sig { void }
    def unfreeze_time!; end

    # sord duck - #to_f looks like a duck type, replacing with untyped
    # Moves the time for the throttles, `Time.now` is not affected
    # 
    # _@param_ `duration` — by how many seconds to move. Can be negative.
    sig { params(duration: T.untyped).void }
    def travel!(duration); end

    # sord omit - no YARD type given for "key:", using untyped
    # sord omit - no YARD type given for "capacity:", using untyped
    # sord omit - no YARD type given for "leak_rate:", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(key: T.untyped, capacity: T.untyped, leak_rate: T.untyped).returns(T.untyped) }
    def state(key:, capacity:, leak_rate:); end

    # sord omit - no YARD type given for "key:", using untyped
    # sord omit - no YARD type given for "capacity:", using untyped
    # sord omit - no YARD type given for "leak_rate:", using untyped
    # sord omit - no YARD type given for "n_tokens:", using untyped
    # sord omit - no YARD return type given, using untyped
    sig do
      params(
        key: T.untyped,
        capacity: T.untyped,
        leak_rate: T.untyped,
        n_tokens: T.untyped
      ).returns(T.untyped)
    end
    def add_tokens(key:, capacity:, leak_rate:, n_tokens:); end

    # sord omit - no YARD type given for "key:", using untyped
    # sord omit - no YARD type given for "capacity:", using untyped
    # sord omit - no YARD type given for "leak_rate:", using untyped
    # sord omit - no YARD type given for "n_tokens:", using untyped
    # sord omit - no YARD return type given, using untyped
    sig do
      params(
        key: T.untyped,
        capacity: T.untyped,
        leak_rate: T.untyped,
        n_tokens: T.untyped
      ).returns(T.untyped)
    end
    def add_tokens_conditionally(key:, capacity:, leak_rate:, n_tokens:); end

    # sord omit - no YARD type given for "key:", using untyped
    # sord omit - no YARD type given for "block_for:", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(key: T.untyped, block_for: T.untyped).returns(T.untyped) }
    def set_block(key:, block_for:); end

    # sord omit - no YARD type given for "key:", using untyped
    # sord omit - no YARD return type given, using untyped
    # The callers compare the result with `Time.now`, so it has to be relative to that and not to our own clock
    sig { params(key: T.untyped).returns(T.untyped) }
    def blocked_until(key:); end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def prune; end

    # sord omit - no YARD return type given, using untyped
    # Changes whenever a block may have been lifted without `Time.now` changing, see {Pecorino::CachedThrottle}
    sig { returns(T.untyped) }
    def cache_namespace; end

    # sord omit - no YARD type given for "after:", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(after: T.untyped).returns(T.untyped) }
    def events(after: 0); end

    # sord omit - no YARD return type given, using untyped
    # What was meant to be filled, but did not get used afterwards
    sig { returns(T.untyped) }
    def unused_fills; end

    # sord omit - no YARD type given for "key", using untyped
    sig { params(key: T.untyped).returns(T::Boolean) }
    def filled?(key); end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def last_event_number; end

    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(key: T.untyped).returns(T.untyped) }
    def capacity_of(key); end

    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(key: T.untyped).returns(T.untyped) }
    def level_of(key); end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def with_stopped_time; end

    # sord omit - no YARD return type given, using untyped
    # Returns the remaining duration of every block in effect. This is a range from what remains now to what would have remained
    # if the test took no time since the block was set.
    sig { returns(T.untyped) }
    def remaining_blocks; end

    # sord omit - no YARD type given for "throttle_or_key", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(throttle_or_key: T.untyped).returns(T.untyped) }
    def self.key_of(throttle_or_key); end

    # sord omit - no YARD type given for "type", using untyped
    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD type given for "n_tokens", using untyped
    # sord omit - no YARD type given for "barely:", using untyped
    # sord omit - no YARD return type given, using untyped
    sig do
      params(
        type: T.untyped,
        key: T.untyped,
        n_tokens: T.untyped,
        barely: T.untyped
      ).returns(T.untyped)
    end
    def record(type, key, n_tokens = nil, barely: false); end

    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD type given for "n_tokens", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(key: T.untyped, n_tokens: T.untyped).returns(T.untyped) }
    def record_fillup(key, n_tokens); end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def next_number; end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def monotonic_time; end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def now; end

    # sord omit - no YARD return type given, using untyped
    # Only up to date after calling `now`
    sig { returns(T.untyped) }
    def travelled; end

    # sord omit - no YARD return type given, using untyped
    # Returns the monotonic time, moved by as much as `Time.now` has been moved in the test. Real changes of the wall clock affect
    # both `Time.now` and CLOCK_REALTIME, so the difference between the two is what the test has done.
    sig { returns(T.untyped) }
    def follow_time; end

    # sord omit - no YARD type given for "wall", using untyped
    # sord omit - no YARD type given for "time", using untyped
    # sord omit - no YARD return type given, using untyped
    # Rails cuts off the fraction of the second, so freezing would send us back in time
    sig { params(wall: T.untyped, time: T.untyped).returns(T.untyped) }
    def restore_precision(wall, time); end

    # sord omit - no YARD type given for "wall", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(wall: T.untyped).returns(T.untyped) }
    def lost_precision(wall); end

    # sord omit - no YARD type given for "wall", using untyped
    sig { params(wall: T.untyped).returns(T::Boolean) }
    def frozen_at?(wall); end

    # sord omit - no YARD return type given, using untyped
    # The clock may get changed, or the thread suspended, in between the reads. The difference would then look like time travel.
    sig { returns(T.untyped) }
    def read_clocks; end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def wall_time; end

    # sord omit - no YARD type given for "clock_id", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(clock_id: T.untyped).returns(T.untyped) }
    def read_clock(clock_id); end

    # sord omit - no YARD type given for "duration", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(duration: T.untyped).returns(T.untyped) }
    def nanoseconds(duration); end

    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD type given for "capacity", using untyped
    # sord omit - no YARD type given for "leak_rate", using untyped
    # sord omit - no YARD type given for "t", using untyped
    # sord omit - no YARD return type given, using untyped
    sig do
      params(
        key: T.untyped,
        capacity: T.untyped,
        leak_rate: T.untyped,
        t: T.untyped
      ).returns(T.untyped)
    end
    def level_after_leak(key, capacity, leak_rate, t); end

    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD return type given, using untyped
    # Needs the limits, so they have to be stored first
    sig { params(key: T.untyped).returns(T.untyped) }
    def steady_level(key); end

    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD return type given, using untyped
    # To be used when the application uses the throttle. The block gets set after the last refusal was counted, so the throttle can only be
    # drained once it gets used again.
    sig { params(key: T.untyped).returns(T.untyped) }
    def latch_for(key); end

    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(key: T.untyped).returns(T.untyped) }
    def closed_latch(key); end

    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD return type given, using untyped
    # The most recent `fill!` or `drain!` wins
    sig { params(key: T.untyped).returns(T.untyped) }
    def last_latch(key); end

    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(key: T.untyped).returns(T.untyped) }
    def empty(key); end

    # sord omit - no YARD type given for "level", using untyped
    # sord omit - no YARD type given for "elapsed", using untyped
    # sord omit - no YARD type given for "leak_rate", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(level: T.untyped, elapsed: T.untyped, leak_rate: T.untyped).returns(T.untyped) }
    def leak(level, elapsed, leak_rate); end

    # sord omit - no YARD type given for "key", using untyped
    # sord omit - no YARD type given for "level", using untyped
    # sord omit - no YARD type given for "leak_rate", using untyped
    # sord omit - no YARD type given for "t", using untyped
    # sord omit - no YARD type given for "steady_level", using untyped
    # sord omit - no YARD return type given, using untyped
    sig do
      params(
        key: T.untyped,
        level: T.untyped,
        leak_rate: T.untyped,
        t: T.untyped,
        steady_level: T.untyped
      ).returns(T.untyped)
    end
    def store_level(key, level, leak_rate, t, steady_level); end

    # sord omit - no YARD type given for "level", using untyped
    # sord omit - no YARD type given for "capacity", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(level: T.untyped, capacity: T.untyped).returns(T.untyped) }
    def level_and_full(level, capacity); end

    # sord omit - no YARD type given for "level", using untyped
    # sord omit - no YARD return type given, using untyped
    # 10 tokens leaking for exactly 60 seconds at 10/60 per second may leave 1e-15 of a token, which is enough to refuse a request
    sig { params(level: T.untyped).returns(T.untyped) }
    def tidy(level); end

    # @api private
    class Event < Struct
      # Returns the value of attribute number
      sig { returns(Object) }
      attr_accessor :number

      # Returns the value of attribute type
      sig { returns(Object) }
      attr_accessor :type

      # Returns the value of attribute key
      sig { returns(Object) }
      attr_accessor :key

      # Returns the value of attribute n_tokens
      sig { returns(Object) }
      attr_accessor :n_tokens

      # Returns the value of attribute barely
      sig { returns(Object) }
      attr_accessor :barely

      # Returns the value of attribute level
      sig { returns(Object) }
      attr_accessor :level

      # Returns the value of attribute filled
      sig { returns(Object) }
      attr_accessor :filled
    end

    # The `steady_level` only leaks when the test moves the time, and not because the test takes time
    class Bucket < Struct
      # Returns the value of attribute number
      sig { returns(Object) }
      attr_accessor :number

      # Returns the value of attribute level
      sig { returns(Object) }
      attr_accessor :level

      # Returns the value of attribute time
      sig { returns(Object) }
      attr_accessor :time

      # Returns the value of attribute empty_at
      sig { returns(Object) }
      attr_accessor :empty_at

      # Returns the value of attribute steady_level
      sig { returns(Object) }
      attr_accessor :steady_level

      # Returns the value of attribute travelled
      sig { returns(Object) }
      attr_accessor :travelled
    end

    # What `fill!` and `drain!` have decided about the throttles. While it is closed there is no bucket involved, and so nothing can leak.
    class Latch
      # sord omit - no YARD type given for "number", using untyped
      # sord omit - no YARD type given for "subject", using untyped
      # sord omit - no YARD type given for "leaving:", using untyped
      # sord omit - no YARD type given for "refusals:", using untyped
      # sord omit - no YARD type given for "open:", using untyped
      sig do
        params(
          number: T.untyped,
          subject: T.untyped,
          leaving: T.untyped,
          refusals: T.untyped,
          open: T.untyped
        ).void
      end
      def initialize(number, subject, leaving: 0, refusals: nil, open: false); end

      sig { returns(T::Boolean) }
      def fill?; end

      # sord omit - no YARD type given for "key", using untyped
      sig { params(key: T.untyped).returns(T::Boolean) }
      def closed?(key); end

      # sord omit - no YARD type given for "key", using untyped
      sig { params(key: T.untyped).returns(T::Boolean) }
      def used_up?(key); end

      # sord omit - no YARD type given for "key", using untyped
      # True just the first time it gets asked once the refusals are used up
      sig { params(key: T.untyped).returns(T::Boolean) }
      def drain_once?(key); end

      sig { returns(T::Boolean) }
      def limits_refusals?; end

      # sord omit - no YARD type given for "key", using untyped
      # sord omit - no YARD type given for "capacity", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(key: T.untyped, capacity: T.untyped).returns(T.untyped) }
      def room(key, capacity); end

      # sord omit - no YARD type given for "key", using untyped
      # sord omit - no YARD type given for "n_tokens", using untyped
      # sord omit - no YARD type given for "capacity", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(key: T.untyped, n_tokens: T.untyped, capacity: T.untyped).returns(T.untyped) }
      def take(key, n_tokens, capacity); end

      # sord omit - no YARD type given for "key", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(key: T.untyped).returns(T.untyped) }
      def refuse(key); end

      # sord omit - no YARD type given for :number, using untyped
      # Returns the value of attribute number.
      sig { returns(T.untyped) }
      attr_reader :number

      # sord omit - no YARD type given for :subject, using untyped
      # Returns the value of attribute subject.
      sig { returns(T.untyped) }
      attr_reader :subject
    end
  end

  # A throttle or leaky bucket which was used in a test. Obtain it from {Pecorino::TestAdapter#throttles_touched}. It shows the throttle as it
  # is now, and not as it was at the time.
  class TestThrottle
    # sord omit - no YARD type given for "adapter", using untyped
    # sord omit - no YARD type given for "key", using untyped
    sig { params(adapter: T.untyped, key: T.untyped).void }
    def initialize(adapter, key); end

    # _@return_ — nil if the throttle was blocked every time, as the capacity is not looked at then
    sig { returns(T.nilable(Numeric)) }
    def capacity; end

    # The current level. It only leaks when the test moves the time, and not because the test takes time - so it can be higher than
    # the `level` from the state of the bucket. If you want to know whether something has filled it use `assert_throttle_filled`
    # 
    # _@return_ — nil if the capacity is not known
    sig { returns(T.nilable(Float)) }
    def level; end

    # _@return_ — always false for a {Pecorino::LeakyBucket}, since only throttles have a block
    sig { returns(T::Boolean) }
    def blocked?; end

    # sord omit - no YARD type given for "**options", using untyped
    # sord omit - no YARD return type given, using untyped
    # Makes the throttle refuse requests until it gets drained, see {Pecorino::TestAdapter#fill!}
    sig { params(options: T.untyped, block: T.untyped).returns(T.untyped) }
    def fill!(**options, &block); end

    # Makes the throttle accept requests again, see {Pecorino::TestAdapter#drain!}
    sig { void }
    def drain!; end

    # sord omit - no YARD type given for "other", using untyped
    # sord omit - no YARD return type given, using untyped
    # Throttles with the same key are the same throttle
    sig { params(other: T.untyped).returns(T.untyped) }
    def ==(other); end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def hash; end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def inspect; end

    sig { returns(String) }
    attr_reader :key

    # sord omit - no YARD type given for :adapter, using untyped
    sig { returns(T.untyped) }
    attr_reader :adapter
  end

  # Gives every running test its own `Pecorino.adapter`, so that tests can run in parallel threads. The adapter is found via the storage of
  # the current Fiber, which threads and fibers started by the test inherit. Gets activated by {Pecorino::TestHelper}, and is not
  # there in production.
  # 
  # @api private
  module TestIsolation
    STORAGE_KEY = T.let(:pecorino_test_slot, T.untyped)

    # sord omit - no YARD type given for "adapter", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(adapter: T.untyped).returns(T.untyped) }
    def self.start(adapter); end

    # sord omit - no YARD type given for "slot", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(slot: T.untyped).returns(T.untyped) }
    def self.finish(slot); end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def self.current_slot; end

    # What `Pecorino.adapter` is in one test. Without an adapter it is the one of the application.
    class Slot < Struct
      # Returns the value of attribute adapter
      sig { returns(Object) }
      attr_accessor :adapter
    end

    # Takes precedence over the methods of the Pecorino module. An adapter assigned in a test is gone once the test ends.
    module AdapterOverride
      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def adapter; end

      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(adapter: T.untyped).returns(T.untyped) }
      def adapter=(adapter); end
    end
  end

  # The throttles which were used in a test, in the order of their first use. Obtain them from {Pecorino::TestAdapter#throttles_touched}.
  # This is always a collection, also if there is just one throttle or none.
  class TestThrottles
    include Enumerable

    # sord omit - no YARD type given for "throttles", using untyped
    sig { params(throttles: T.untyped).void }
    def initialize(throttles); end

    # sord omit - no YARD return type given, using untyped
    sig { params(block: T.proc.params(throttle: Pecorino::TestThrottle).void).returns(T.untyped) }
    def each(&block); end

    sig { returns(T::Array[String]) }
    def keys; end

    # sord omit - no YARD type given for "**options", using untyped
    # sord omit - no YARD return type given, using untyped
    # Makes all of these throttles refuse requests until they get drained, see {Pecorino::TestAdapter#fill!}
    sig { params(options: T.untyped, block: T.untyped).returns(T.untyped) }
    def fill!(**options, &block); end

    # Makes all of these throttles accept requests again, see {Pecorino::TestAdapter#drain!}
    sig { void }
    def drain!; end

    # sord omit - no YARD type given for "other", using untyped
    # _@return_ — the throttles which are in both
    sig { params(other: T.untyped).returns(Pecorino::TestThrottles) }
    def &(other); end

    # sord omit - no YARD type given for "other", using untyped
    # _@return_ — the throttles which are not in the other one
    sig { params(other: T.untyped).returns(Pecorino::TestThrottles) }
    def -(other); end

    # sord omit - no YARD type given for "other", using untyped
    # _@return_ — the throttles which are in any of the two
    sig { params(other: T.untyped).returns(Pecorino::TestThrottles) }
    def |(other); end

    sig { returns(Integer) }
    def size; end

    sig { returns(T::Boolean) }
    def empty?; end

    # sord omit - no YARD type given for "other", using untyped
    # sord omit - no YARD return type given, using untyped
    # Two collections are equal if they contain the same throttles, in any order
    sig { params(other: T.untyped).returns(T.untyped) }
    def ==(other); end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def inspect; end
  end

  # The cached throttles can be used when you want to lift your throttle blocks into
  # a higher-level cache. If you are dealing with clients which are hammering on your
  # throttles a lot, it is useful to have a process-local cache of the timestamp when
  # the blocks that are set are going to expire. If you are running, say, 10 web app
  # containers - and someone is hammering at an endpoint which starts blocking -
  # you don't really need to query your DB for every request. The first request indicated
  # as "blocked" by Pecorino can write a cache entry into a shared in-memory table,
  # and all subsequent calls to the same process can reuse that `blocked_until` value
  # to quickly refuse the request
  class CachedThrottle
    # sord warn - ActiveSupport::Cache::Store wasn't able to be resolved to a constant in this project
    # _@param_ `cache_store` — the store for the cached blocks. We recommend a MemoryStore per-process.
    # 
    # _@param_ `throttle` — the throttle to cache
    sig { params(cache_store: ActiveSupport::Cache::Store, throttle: Pecorino::Throttle).void }
    def initialize(cache_store, throttle); end

    # sord omit - no YARD type given for "n", using untyped
    # sord omit - no YARD return type given, using untyped
    # Increments the cached throttle by the given number of tokens. If there is currently a known cached block on that throttle
    # an exception will be raised immediately instead of querying the actual throttle data. Otherwise the call gets forwarded
    # to the underlying throttle.
    # 
    # _@see_ `Pecorino::Throttle#request!`
    sig { params(n: T.untyped).returns(T.untyped) }
    def request!(n = 1); end

    # sord omit - no YARD type given for "n", using untyped
    # sord omit - no YARD return type given, using untyped
    # Returns the cached `state` for the throttle if there is a currently active block for that throttle in the cache. Otherwise forwards to underlying throttle.
    # 
    # _@see_ `Pecorino::Throttle#request!`
    sig { params(n: T.untyped).returns(T.untyped) }
    def request(n = 1); end

    # sord omit - no YARD type given for "n", using untyped
    # Returns `false` if there is a currently active block for that throttle in the cache. Otherwise forwards to underlying throttle.
    # 
    # _@see_ `Pecorino::Throttle#able_to_accept?`
    sig { params(n: T.untyped).returns(T::Boolean) }
    def able_to_accept?(n = 1); end

    # sord omit - no YARD return type given, using untyped
    # Does not run the block  if there is a currently active block for that throttle in the cache. Otherwise forwards to underlying throttle.
    # 
    # _@see_ `Pecorino::Throttle#throttled`
    sig { params(blk: T.untyped).returns(T.untyped) }
    def throttled(&blk); end

    # sord omit - no YARD return type given, using untyped
    # Returns the key of the throttle
    # 
    # _@see_ `Pecorino::Throttle#key`
    sig { returns(T.untyped) }
    def key; end

    # sord omit - no YARD return type given, using untyped
    # Returns the cached `state` for the throttle if there is a currently active block for that throttle in the cache. Otherwise forwards to underlying throttle.
    # 
    # _@see_ `Pecorino::Throttle#state`
    sig { returns(T.untyped) }
    def state; end

    # sord omit - no YARD type given for "state", using untyped
    # sord omit - no YARD return type given, using untyped
    sig { params(state: T.untyped).returns(T.untyped) }
    def write_cache_blocked_state(state); end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def read_cached_blocked_state; end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def cache_key; end
  end

  # Checks for what your application did with its throttles, with a module to include for every supported test framework.
  # {Pecorino::TestHelper} picks the right one. All of them need the test adapter, and raise with `use_real_pecorino!`.
  module TestAssertions
    # Repeats something until it should get refused
    # 
    # @api private
    class Limit
      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "n_times", using untyped
      # sord omit - no YARD type given for "key:", using untyped
      sig { params(adapter: T.untyped, n_times: T.untyped, key: T.untyped).void }
      def initialize(adapter, n_times, key: nil); end

      sig { params(block: T.untyped).returns(T::Boolean) }
      def reached?(&block); end

      sig { returns(T::Boolean) }
      def refused?; end

      # sord omit - no YARD type given for "number", using untyped
      sig { params(number: T.untyped).returns(T::Boolean) }
      def refused_after?(number); end

      # sord omit - no YARD type given for "events", using untyped
      # With `able_to_accept?` the application refuses the call by itself. The call which takes the last token may look at the state as well,
      # but that one got accepted.
      sig { params(events: T.untyped).returns(T::Boolean) }
      def found_full?(events); end

      sig { returns(T::Boolean) }
      def overflowed?; end

      # sord omit - no YARD type given for "reality", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(reality: T.untyped).returns(T.untyped) }
      def fail_with(reality); end

      # sord omit - no YARD type given for :failure_message, using untyped
      sig { returns(T.untyped) }
      attr_reader :failure_message
    end

    # Matchers for what your application did with its throttles. {Pecorino::TestHelper} includes them for RSpec.
    # 
    # The key can be a String (which has to match exactly), a Regexp, a {Pecorino::Throttle} or a {Pecorino::LeakyBucket}.
    module RSpec
      # sord omit - no YARD return type given, using untyped
      # Checks that the throttle has accepted tokens in the block. It does not matter whether they have leaked out since. Calls which got
      # refused do not count. {Pecorino::LeakyBucket#fillup} always counts with the amount requested, also if the bucket overflows or was
      # full already. A call with a negative amount is not an increment, and does not undo one.
      # 
      # _@param_ `key` — the throttle
      # 
      # ```ruby
      # expect { post "/login" }.to increment_throttle("login:127.0.0.1")
      # expect { wallet.withdraw(20) }.to increment_throttle("wallet").requesting(20).once
      # ```
      sig { params(key: T.any(String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket)).returns(T.untyped) }
      def increment_throttle(key); end

      # sord omit - no YARD return type given, using untyped
      # Checks that not a single throttle has accepted tokens in the block, only works with `not_to`. With `not_to increment_throttle(key)`
      # the throttle has to be used somewhere in the test, otherwise a typo in the key would go unnoticed.
      # 
      # ```ruby
      # expect { get "/" }.not_to increment_any_throttles
      # ```
      sig { returns(T.untyped) }
      def increment_any_throttles; end

      # sord omit - no YARD return type given, using untyped
      # Checks that the throttle or bucket got full at some point in the block, even if it has leaked since
      # 
      # _@param_ `key` — the throttle
      # 
      # ```ruby
      # expect { 5.times { upload(file) } }.to fill_throttle("uploads")
      # ```
      sig { params(key: T.any(String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottles)).returns(T.untyped) }
      def fill_throttle(key); end

      # sord omit - no YARD return type given, using untyped
      # Checks that the block can be called that many times, and gets refused the next time. The time stands still for the throttles meanwhile,
      # so it does not matter how long the calls take. If the refused call raises, the error gets rescued.
      # 
      # _@param_ `n_times` — how many calls have to be accepted
      # 
      # _@param_ `key` — the throttle which has to refuse the call
      # 
      # ```ruby
      # expect { post "/login" }.to be_throttled_after(5)
      # ```
      sig { params(n_times: Integer, key: T.nilable(T.any(String, Regexp, Pecorino::Throttle, Pecorino::TestThrottles))).returns(T.untyped) }
      def be_throttled_after(n_times, key: nil); end

      # sord omit - no YARD return type given, using untyped
      # Checks that the throttle is blocked at the moment, and with `for` how much longer that lasts - give or take one second
      # 
      # ```ruby
      # expect("login:127.0.0.1").to be_throttled.for(1.hour)
      # ```
      sig { returns(T.untyped) }
      def be_throttled; end
    end

    # Describes what has happened to the throttles
    # 
    # @api private
    class Usage
      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "events", using untyped
      sig { params(adapter: T.untyped, events: T.untyped).void }
      def initialize(adapter, events); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def lines; end

      # sord omit - no YARD type given for "events", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(events: T.untyped).returns(T.untyped) }
      def self.format_calls(events); end

      # sord omit - no YARD type given for "n_tokens", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(n_tokens: T.untyped).returns(T.untyped) }
      def self.format_tokens(n_tokens); end

      # sord omit - no YARD type given for "number", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(number: T.untyped).returns(T.untyped) }
      def self.format_number(number); end

      # sord omit - no YARD type given for "count", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(count: T.untyped).returns(T.untyped) }
      def self.format_times(count); end

      # sord omit - no YARD type given for "events", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(events: T.untyped).returns(T.untyped) }
      def summarize(events); end

      # sord omit - no YARD type given for "key", using untyped
      # sord omit - no YARD type given for "events", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(key: T.untyped, events: T.untyped).returns(T.untyped) }
      def capacity(key, events); end

      # sord omit - no YARD type given for "key", using untyped
      # sord omit - no YARD type given for "events", using untyped
      # sord omit - no YARD return type given, using untyped
      # Somebody who expects it to open because of `travel` will wonder
      sig { params(key: T.untyped, events: T.untyped).returns(T.untyped) }
      def filled(key, events); end
    end

    # @api private
    class Blocks
      TOLERANCE = T.let(1, T.untyped)

      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "key:", using untyped
      # sord omit - no YARD type given for "block_for:", using untyped
      sig { params(adapter: T.untyped, key: T.untyped, block_for: T.untyped).void }
      def initialize(adapter, key: nil, block_for: nil); end

      sig { returns(T::Boolean) }
      def expected?; end

      sig { returns(T::Boolean) }
      def refuted?; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message_when_negated; end

      sig { returns(T::Boolean) }
      def none?; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def own; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def blocks_in_effect; end

      # sord omit - no YARD type given for "seconds", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(seconds: T.untyped).returns(T.untyped) }
      def format_seconds(seconds); end
    end

    # Checks whether a throttle got full at some point. This gets recorded with every fillup and disregards what has leaked out because
    # the test takes time - otherwise 5 calls would practically never fill a bucket with the capacity of 5.
    # 
    # @api private
    class Filling
      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "key:", using untyped
      sig { params(adapter: T.untyped, key: T.untyped).void }
      def initialize(adapter, key:); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def during; end

      sig { returns(T::Boolean) }
      def expected?; end

      sig { returns(T::Boolean) }
      def refuted?; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message_when_negated; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def events; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def accepted; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def highest_levels; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def reason; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def usage; end
    end

    # Finds out which throttle is meant, and describes what has happened to the others
    # 
    # @api private
    class Subject
      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "key", using untyped
      sig { params(adapter: T.untyped, key: T.untyped).void }
      def initialize(adapter, key); end

      # sord omit - no YARD type given for "key", using untyped
      sig { params(key: T.untyped).returns(T::Boolean) }
      def match?(key); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def name; end

      # Every throttle of a collection has to match, but for a Regexp one of them is enough
      sig { returns(T::Boolean) }
      def all?; end

      # A misspelled key never matches, and then checking that nothing has happened to the throttle would always succeed. So it has to match
      # something that was used in the test, inside or outside of the block. A throttle or a handle can't be misspelled.
      sig { returns(T::Boolean) }
      def unknown?; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def unknown_message; end

      # sord omit - no YARD type given for "keys", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(keys: T.untyped).returns(T.untyped) }
      def suggestion(keys); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def exact_key; end
    end

    # Assertions about what your application did with its throttles. {Pecorino::TestHelper} includes them for Minitest.
    # 
    # The `key:` can be a String (which has to match exactly), a Regexp, a {Pecorino::Throttle} or a {Pecorino::LeakyBucket}.
    module Minitest
      # Asserts that the throttle has accepted tokens. It does not matter whether they have leaked out since. Calls which got refused do not
      # count. {Pecorino::LeakyBucket#fillup} always counts with the amount requested, also if the bucket overflows or was full already.
      # A call with a negative amount is not an increment, and does not undo one.
      # 
      # _@param_ `key` — the throttle
      # 
      # _@param_ `requested` — how many tokens a single call has requested. Two calls with 10 tokens are not a call with 20.
      # 
      # _@param_ `times` — the exact number of calls, with that many tokens if `requested` is given
      # 
      # _@return_ — the return value of the block
      # 
      # ```ruby
      # assert_throttle_incremented(key: "login:127.0.0.1") { post "/login" }
      # ```
      # 
      # When a call costs more than one token
      # ```ruby
      # assert_throttle_incremented(key: "wallet", requested: 20) { wallet.withdraw(20) }
      # ```
      sig do
        params(
          key: T.any(String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket),
          requested: T.nilable(Numeric),
          times: T.nilable(Integer),
          block: T.untyped
        ).returns(Object)
      end
      def assert_throttle_incremented(key:, requested: nil, times: nil, &block); end

      # Asserts that the block can be called that many times, and gets refused the next time. The time stands still for the throttles meanwhile,
      # so it does not matter how long the calls take. If the refused call raises, the error gets rescued.
      # 
      # _@param_ `n_times` — how many calls have to be accepted
      # 
      # _@param_ `key` — the throttle which has to refuse the call
      # 
      # ```ruby
      # assert_throttled_after(5) { post "/login" }
      # assert_response :too_many_requests
      # ```
      sig { params(n_times: Integer, key: T.nilable(T.any(String, Regexp, Pecorino::Throttle, Pecorino::TestThrottles)), block: T.untyped).void }
      def assert_throttled_after(n_times, key: nil, &block); end

      # Asserts that the throttle has not accepted tokens. It has to be used somewhere in the test though, checking it with `able_to_accept?`
      # is enough - otherwise a typo in the key would go unnoticed. If it does not get used at all see {#refute_any_throttles_incremented}
      # 
      # _@param_ `key` — the throttle
      # 
      # _@return_ — the return value of the block
      # 
      # ```ruby
      # refute_throttle_incremented(key: "login:127.0.0.1") { post "/login", params: {password: "correct"} }
      # ```
      sig { params(key: T.any(String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottles), block: T.untyped).returns(Object) }
      def refute_throttle_incremented(key:, &block); end

      # Asserts that not a single throttle has accepted tokens
      # 
      # _@return_ — the return value of the block
      # 
      # ```ruby
      # refute_any_throttles_incremented { get "/" }
      # ```
      sig { params(block: T.untyped).returns(Object) }
      def refute_any_throttles_incremented(&block); end

      # Asserts that the throttle or bucket got full at some point, even if it has leaked since. The time your test takes does not matter,
      # 5 tokens will fill a bucket with the capacity of 5 no matter how far apart they are - unless the test moves the time.
      # 
      # _@param_ `key` — the throttle
      # 
      # _@return_ — the return value of the block
      # 
      # ```ruby
      # assert_throttle_filled(key: "uploads") { 5.times { upload(file) } }
      # ```
      sig { params(key: T.any(String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottles), block: T.untyped).returns(Object) }
      def assert_throttle_filled(key:, &block); end

      # Asserts that the throttle or bucket did not get full at any point. It has to be used somewhere in the test, same as with
      # {#refute_throttle_incremented}
      # 
      # _@param_ `key` — the throttle
      # 
      # _@return_ — the return value of the block
      sig { params(key: T.any(String, Regexp, Pecorino::Throttle, Pecorino::LeakyBucket, Pecorino::TestThrottles), block: T.untyped).returns(Object) }
      def refute_throttle_filled(key:, &block); end

      # sord duck - #to_f looks like a duck type, replacing with untyped
      # Asserts that the throttle is blocked at the moment
      # 
      # _@param_ `key` — the throttle
      # 
      # _@param_ `block_for` — for how many more seconds, give or take one second. The time the test itself takes is accounted for.
      # 
      # ```ruby
      # assert_throttled(key: "login:127.0.0.1", block_for: 1.hour)
      # ```
      sig { params(key: T.any(String, Regexp, Pecorino::Throttle), block_for: T.nilable(T.untyped)).void }
      def assert_throttled(key:, block_for: nil); end

      # Asserts that the throttle is not blocked at the moment. It may still be full and refuse the next request. It has to be used somewhere
      # in the test, same as with {#refute_throttle_incremented}
      # 
      # _@param_ `key` — the throttle
      sig { params(key: T.any(String, Regexp, Pecorino::Throttle)).void }
      def refute_throttled(key:); end
    end

    # @api private
    class Increments
      TOLERANCE = T.let(0.000001, T.untyped)

      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "key:", using untyped
      # sord omit - no YARD type given for "requested:", using untyped
      # sord omit - no YARD type given for "times:", using untyped
      sig do
        params(
          adapter: T.untyped,
          key: T.untyped,
          requested: T.untyped,
          times: T.untyped
        ).void
      end
      def initialize(adapter, key: nil, requested: nil, times: nil); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def during; end

      sig { returns(T::Boolean) }
      def expected?; end

      sig { returns(T::Boolean) }
      def refuted?; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message_when_negated; end

      sig { returns(T::Boolean) }
      def none?; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def events; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def accepted; end

      # sord omit - no YARD type given for "type", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(type: T.untyped).returns(T.untyped) }
      def own(type); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def reasons; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def usage; end

      # sord omit - no YARD type given for "events", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(events: T.untyped).returns(T.untyped) }
      def format_calls(events); end

      # sord omit - no YARD type given for "n_tokens", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(n_tokens: T.untyped).returns(T.untyped) }
      def format_tokens(n_tokens); end

      # sord omit - no YARD type given for "count", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(count: T.untyped).returns(T.untyped) }
      def format_times(count); end
    end

    # @api private
    class BeThrottled
      # sord omit - no YARD type given for "adapter", using untyped
      sig { params(adapter: T.untyped).void }
      def initialize(adapter); end

      # sord omit - no YARD type given for "duration", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(duration: T.untyped).returns(T.untyped) }
      def for(duration); end

      # sord omit - no YARD type given for "key", using untyped
      sig { params(key: T.untyped).returns(T::Boolean) }
      def matches?(key); end

      # sord omit - no YARD type given for "key", using untyped
      sig { params(key: T.untyped).returns(T::Boolean) }
      def does_not_match?(key); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def description; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message_when_negated; end

      # sord omit - no YARD type given for "key", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(key: T.untyped).returns(T.untyped) }
      def blocks(key); end
    end

    # If a test fails and there was a throttle refusing something, that may well be the reason - and quite a puzzle if all you see is a 429.
    # The opposite puzzle is a `fill!` for a throttle which nothing uses, where the 429 never comes.
    # 
    # @api private
    module FailureNote
      TRAVEL_HINT = T.let("The block was about to end in less than a second. Rails cuts off the fraction when travelling, so if you wanted to arrive " \
"at the end of it use `travel(duration, with_usec: true)`", T.untyped)

      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD return type given, using untyped
      # _@param_ `message` — what the test failed with. An assertion of ours may have said it all already.
      sig { params(adapter: T.untyped, message: String).returns(T.untyped) }
      def self.for(adapter, message); end

      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "message", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(adapter: T.untyped, message: T.untyped).returns(T.untyped) }
      def self.refusals(adapter, message); end

      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "message", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(adapter: T.untyped, message: T.untyped).returns(T.untyped) }
      def self.unused_fills(adapter, message); end

      # Gets mixed into the failures of Minitest. This has to be a module, as parallel tests marshal the failures.
      module Message
        # sord omit - no YARD return type given, using untyped
        sig { returns(T.untyped) }
        def message; end

        # sord omit - no YARD type given for :pecorino_note, using untyped
        sig { params(pecorino_note: T.untyped).returns(T.untyped) }
        attr_writer :pecorino_note
      end
    end

    # @api private
    class FillThrottle
      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "key", using untyped
      sig { params(adapter: T.untyped, key: T.untyped).void }
      def initialize(adapter, key); end

      # sord omit - no YARD type given for "block", using untyped
      sig { params(block: T.untyped).returns(T::Boolean) }
      def matches?(block); end

      # sord omit - no YARD type given for "block", using untyped
      sig { params(block: T.untyped).returns(T::Boolean) }
      def does_not_match?(block); end

      sig { returns(T::Boolean) }
      def supports_block_expectations?; end

      sig { returns(T::Boolean) }
      def supports_value_expectations?; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def description; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message_when_negated; end

      # sord omit - no YARD type given for "block", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(block: T.untyped).returns(T.untyped) }
      def run(block); end
    end

    # @api private
    class BeThrottledAfter
      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "n_times", using untyped
      # sord omit - no YARD type given for "key:", using untyped
      sig { params(adapter: T.untyped, n_times: T.untyped, key: T.untyped).void }
      def initialize(adapter, n_times, key: nil); end

      # sord omit - no YARD type given for "block", using untyped
      sig { params(block: T.untyped).returns(T::Boolean) }
      def matches?(block); end

      # sord omit - no YARD type given for "_block", using untyped
      sig { params(_block: T.untyped).returns(T::Boolean) }
      def does_not_match?(_block); end

      sig { returns(T::Boolean) }
      def supports_block_expectations?; end

      sig { returns(T::Boolean) }
      def supports_value_expectations?; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def description; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message; end
    end

    # @api private
    class IncrementThrottle
      # sord omit - no YARD type given for "adapter", using untyped
      # sord omit - no YARD type given for "key", using untyped
      sig { params(adapter: T.untyped, key: T.untyped).void }
      def initialize(adapter, key); end

      # sord omit - no YARD type given for "n_tokens", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(n_tokens: T.untyped).returns(T.untyped) }
      def requesting(n_tokens); end

      # sord omit - no YARD type given for "count", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(count: T.untyped).returns(T.untyped) }
      def times(count); end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def once; end

      # sord omit - no YARD type given for "block", using untyped
      sig { params(block: T.untyped).returns(T::Boolean) }
      def matches?(block); end

      # sord omit - no YARD type given for "block", using untyped
      sig { params(block: T.untyped).returns(T::Boolean) }
      def does_not_match?(block); end

      sig { returns(T::Boolean) }
      def supports_block_expectations?; end

      sig { returns(T::Boolean) }
      def supports_value_expectations?; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def description; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message; end

      # sord omit - no YARD return type given, using untyped
      sig { returns(T.untyped) }
      def failure_message_when_negated; end

      # sord omit - no YARD type given for "block", using untyped
      # sord omit - no YARD return type given, using untyped
      sig { params(block: T.untyped).returns(T.untyped) }
      def run(block); end
    end
  end

  # 
  # Rails generator used for setting up Pecorino in a Rails application.
  # Run it with +bin/rails g pecorino:install+ in your console.
  class InstallGenerator < Rails::Generators::Base
    include ActiveRecord::Generators::Migration
    TEMPLATES = T.let(File.join(File.dirname(__FILE__)), T.untyped)

    # sord omit - no YARD return type given, using untyped
    # Generates monolithic migration file that contains all database changes.
    sig { returns(T.untyped) }
    def create_migration_file; end

    # sord omit - no YARD return type given, using untyped
    sig { returns(T.untyped) }
    def migration_version; end
  end
end
