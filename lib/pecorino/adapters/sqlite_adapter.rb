# frozen_string_literal: true

require_relative "database_adapter"

# Stores leaky buckets and blocks in SQLite.
#
# With a server database, it is really important to use the clock of the database itself so
# that concurrent requests will see consistent bucket level calculations. Since SQLite is
# actually in-process, there is no point using DB functions - and besides, SQLite reduces
# the time precision to the nearest millisecond - and the calculations with timestamps are
# obtuse. Therefore we can use the current time inside the Ruby VM - it doesn't matter all that
# much but saves us on writing some gnarly SQL to have SQLite produce consistent precise timestamps.
class Pecorino::Adapters::SqliteAdapter < Pecorino::Adapters::DatabaseAdapter
  SCHEMA_FILENAME = "sqlite.sql"
  TRANSACTION_ISOLATION = nil # SQLite transactions are always serializable

  STATE_SQL = <<~SQL
    SELECT
      MIN(:capacity, MAX(0.0, level - MAX(0.0, :now_s - last_touched_at) * :leak_rate))
    FROM pecorino_leaky_buckets
    WHERE key = :key
  SQL

  # This has to be the first statement in the transaction, as writing is what obtains the lock on the database
  ENSURE_BUCKET_SQL = <<~SQL
    INSERT INTO pecorino_leaky_buckets
      (key, last_touched_at, may_be_deleted_after, level)
    VALUES
      (:key, :now_s, :now_s + :delete_after_s, 0.0)
    ON CONFLICT (key) DO NOTHING
  SQL

  LOCK_BUCKET_SQL = <<~SQL
    SELECT
      MAX(0.0, level - MAX(0.0, :now_s - last_touched_at) * :leak_rate) AS level_after_leak,
      :now_s AS touched_at
    FROM pecorino_leaky_buckets
    WHERE key = :key
  SQL

  STORE_LEVEL_SQL = <<~SQL
    UPDATE pecorino_leaky_buckets SET
      level = :level,
      last_touched_at = :touched_at,
      may_be_deleted_after = :touched_at + :delete_after_s
    WHERE key = :key
  SQL

  SET_BLOCK_SQL = <<~SQL
    INSERT INTO pecorino_blocks AS t
      (key, blocked_until)
    VALUES
      (:key, :now_s + :block_for)
    ON CONFLICT (key) DO UPDATE SET
      blocked_until = MAX(EXCLUDED.blocked_until, t.blocked_until)
    RETURNING blocked_until
  SQL

  BLOCKED_UNTIL_SQL = <<~SQL
    SELECT blocked_until FROM pecorino_blocks WHERE key = :key AND blocked_until >= :now_s
  SQL

  PRUNE_BLOCKS_SQL = "DELETE FROM pecorino_blocks WHERE blocked_until < :now_s"
  PRUNE_BUCKETS_SQL = "DELETE FROM pecorino_leaky_buckets WHERE may_be_deleted_after < :now_s"

  def set_block(key:, block_for:)
    raise ArgumentError, "block_for must be positive" unless block_for > 0
    blocked_until_s = with_connection { |c| c.select_value(sql(SET_BLOCK_SQL, key: key.to_s, block_for: block_for.to_f)) }
    Time.at(blocked_until_s)
  end

  def blocked_until(key:)
    blocked_until_s = with_connection { |c| c.select_value(sql(BLOCKED_UNTIL_SQL, key: key.to_s)) }
    blocked_until_s && Time.at(blocked_until_s)
  end

  private

  def sql(statement, params = {})
    super(statement, params.merge(now_s: Time.now.to_f))
  end
end
