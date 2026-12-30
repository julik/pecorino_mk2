# frozen_string_literal: true

require_relative "database_adapter"

# Stores leaky buckets and blocks in PostgreSQL
class Pecorino::Adapters::PostgresAdapter < Pecorino::Adapters::DatabaseAdapter
  SCHEMA_FILENAME = "postgres.sql"

  STATE_SQL = <<~SQL
    SELECT
      LEAST(
        :capacity,
        GREATEST(0.0, level - GREATEST(0.0, EXTRACT(EPOCH FROM (clock_timestamp() - last_touched_at))) * :leak_rate)
      )
    FROM pecorino_leaky_buckets
    WHERE key = :key
  SQL

  ENSURE_BUCKET_SQL = <<~SQL
    INSERT INTO pecorino_leaky_buckets
      (key, last_touched_at, may_be_deleted_after, level)
    VALUES
      (:key, clock_timestamp(), clock_timestamp() + ':delete_after_s seconds'::interval, 0.0)
    ON CONFLICT (key) DO NOTHING
  SQL

  LOCK_BUCKET_SQL = <<~SQL
    SELECT
      GREATEST(0.0, level - GREATEST(0.0, EXTRACT(EPOCH FROM (clock_timestamp() - last_touched_at))) * :leak_rate) AS level_after_leak,
      clock_timestamp()::text AS touched_at -- a String, so that ActiveRecord does not touch the precision or the time zone
    FROM pecorino_leaky_buckets
    WHERE key = :key
    FOR UPDATE
  SQL

  STORE_LEVEL_SQL = <<~SQL
    UPDATE pecorino_leaky_buckets SET
      level = :level,
      last_touched_at = :touched_at::timestamptz,
      may_be_deleted_after = :touched_at::timestamptz + ':delete_after_s seconds'::interval
    WHERE key = :key
  SQL

  SET_BLOCK_SQL = <<~SQL
    INSERT INTO pecorino_blocks AS t
      (key, blocked_until)
    VALUES
      (:key, clock_timestamp() + ':block_for seconds'::interval)
    ON CONFLICT (key) DO UPDATE SET
      blocked_until = GREATEST(EXCLUDED.blocked_until, t.blocked_until)
    RETURNING blocked_until
  SQL

  BLOCKED_UNTIL_SQL = <<~SQL
    SELECT blocked_until FROM pecorino_blocks WHERE key = :key AND blocked_until >= clock_timestamp()
  SQL

  # The ARRAY() makes sure the subquery runs just once, otherwise the planner is free to repeat it and ignore the LIMIT
  PRUNE_BLOCKS_SQL = <<~SQL
    DELETE FROM pecorino_blocks WHERE key = ANY(ARRAY(
      SELECT key FROM pecorino_blocks WHERE blocked_until < clock_timestamp() LIMIT 1000 FOR UPDATE SKIP LOCKED
    ))
  SQL

  PRUNE_BUCKETS_SQL = <<~SQL
    DELETE FROM pecorino_leaky_buckets WHERE key = ANY(ARRAY(
      SELECT key FROM pecorino_leaky_buckets WHERE may_be_deleted_after < clock_timestamp() LIMIT 1000 FOR UPDATE SKIP LOCKED
    ))
  SQL

  def set_block(key:, block_for:)
    raise ArgumentError, "block_for must be positive" unless block_for > 0
    with_connection { |c| c.select_value(sql(SET_BLOCK_SQL, key: key.to_s, block_for: block_for.to_f)) }
  end

  def blocked_until(key:)
    with_connection { |c| c.select_value(sql(BLOCKED_UNTIL_SQL, key: key.to_s)) }
  end

  # Rows which are locked are in use, so there is no point in waiting for them
  def prune
    [PRUNE_BLOCKS_SQL, PRUNE_BUCKETS_SQL].each do |statement|
      loop do
        n_deleted = with_connection { |c| c.delete(statement) }
        break if n_deleted.zero?
      end
    end
  end
end
