# frozen_string_literal: true

require_relative "database_adapter"

# Stores leaky buckets and blocks in MySQL. Works with both the `trilogy` and the `mysql2` driver.
#
# There is no RETURNING in MySQL, so everything that writes has to do so in a transaction and
# read the values back. All timestamps are in UTC regardless of the time zone of the connection.
class Pecorino::Adapters::MysqlAdapter < Pecorino::Adapters::DatabaseAdapter
  SCHEMA_FILENAME = "mysql.sql"

  # ActiveRecord quotes numbers as strings for MySQL, and LEAST() would do a string comparison. The addition makes it a number.
  STATE_SQL = <<~SQL
    SELECT
      LEAST(
        :capacity + 0.0,
        GREATEST(0.0, level - GREATEST(0.0, TIMESTAMPDIFF(MICROSECOND, last_touched_at, UTC_TIMESTAMP(6)) / 1e6) * :leak_rate)
      )
    FROM pecorino_leaky_buckets
    WHERE `key` = :key
  SQL

  # An INSERT IGNORE would only take a shared lock on an existing row, and two transactions trying to
  # upgrade it to an exclusive one will deadlock. ON DUPLICATE KEY UPDATE takes the exclusive lock at once.
  ENSURE_BUCKET_SQL = <<~SQL
    INSERT INTO pecorino_leaky_buckets
      (`key`, last_touched_at, may_be_deleted_after, level)
    VALUES
      (:key, UTC_TIMESTAMP(6), UTC_TIMESTAMP(6) + INTERVAL :delete_after_s SECOND, 0.0)
    ON DUPLICATE KEY UPDATE level = level
  SQL

  # UTC_TIMESTAMP is the time at which the statement started. We already hold the lock by then,
  # so the time spent waiting for it is accounted for.
  LOCK_BUCKET_SQL = <<~SQL
    SELECT
      GREATEST(0.0, level - GREATEST(0.0, TIMESTAMPDIFF(MICROSECOND, last_touched_at, UTC_TIMESTAMP(6)) / 1e6) * :leak_rate) AS level_after_leak,
      CAST(UTC_TIMESTAMP(6) AS CHAR) AS touched_at -- a String, so that ActiveRecord does not touch the precision or the time zone
    FROM pecorino_leaky_buckets
    WHERE `key` = :key
    FOR UPDATE
  SQL

  STORE_LEVEL_SQL = <<~SQL
    UPDATE pecorino_leaky_buckets SET
      level = :level,
      last_touched_at = :touched_at,
      may_be_deleted_after = CAST(:touched_at AS DATETIME(6)) + INTERVAL :delete_after_s SECOND
    WHERE `key` = :key
  SQL

  SET_BLOCK_SQL = <<~SQL
    INSERT INTO pecorino_blocks
      (`key`, blocked_until)
    VALUES
      (:key, UTC_TIMESTAMP(6) + INTERVAL :block_for SECOND)
    ON DUPLICATE KEY UPDATE
      blocked_until = GREATEST(blocked_until, UTC_TIMESTAMP(6) + INTERVAL :block_for SECOND)
  SQL

  # Under REPEATABLE READ a plain SELECT may still see the previous block, a locking one will not
  LOCK_BLOCK_SQL = <<~SQL
    SELECT TIMESTAMPDIFF(MICROSECOND, '1970-01-01', blocked_until) / 1e6
    FROM pecorino_blocks
    WHERE `key` = :key
    FOR UPDATE
  SQL

  BLOCKED_UNTIL_SQL = <<~SQL
    SELECT TIMESTAMPDIFF(MICROSECOND, '1970-01-01', blocked_until) / 1e6
    FROM pecorino_blocks
    WHERE `key` = :key AND blocked_until >= UTC_TIMESTAMP(6)
  SQL

  EXPIRED_BLOCKS_SQL = "SELECT `key` FROM pecorino_blocks WHERE blocked_until < UTC_TIMESTAMP(6) LIMIT 1000 FOR UPDATE SKIP LOCKED"
  EXPIRED_BUCKETS_SQL = "SELECT `key` FROM pecorino_leaky_buckets WHERE may_be_deleted_after < UTC_TIMESTAMP(6) LIMIT 1000 FOR UPDATE SKIP LOCKED"

  MAX_DEADLOCK_RETRIES = 10

  def set_block(key:, block_for:)
    raise ArgumentError, "block_for must be positive" unless block_for > 0
    blocked_until_s = transaction do |c|
      c.execute(sql(SET_BLOCK_SQL, key: key.to_s, block_for: block_for.to_f))
      c.select_value(sql(LOCK_BLOCK_SQL, key: key.to_s))
    end
    Time.at(blocked_until_s)
  end

  def blocked_until(key:)
    blocked_until_s = with_connection { |c| c.select_value(sql(BLOCKED_UNTIL_SQL, key: key.to_s)) }
    blocked_until_s && Time.at(blocked_until_s)
  end

  # A DELETE by expiry locks the index on the expiry first and the row second. Fillups lock in reverse order, so the
  # two would deadlock. Skipping the rows which are in use means that pruning never has to wait for a lock.
  def prune
    delete_expired("pecorino_blocks", EXPIRED_BLOCKS_SQL)
    delete_expired("pecorino_leaky_buckets", EXPIRED_BUCKETS_SQL)
  end

  private

  def delete_expired(table_name, expired_keys_sql)
    loop do
      n_deleted = transaction do |c|
        keys = c.select_values(expired_keys_sql)
        # With an IN() the optimizer can choose to scan the entire table, and will then wait for the rows we have skipped
        keys.each { |key| c.execute(sql("DELETE FROM #{table_name} WHERE `key` = :key", key: key)) }
        keys.length
      end
      break if n_deleted.zero?
    end
  end

  # InnoDB may still deadlock if a row gets deleted and inserted again by multiple transactions at once, and expects us
  # to retry. If the caller has opened the transaction only they can do that, since all of it has been rolled back.
  def transaction
    n_retries = 0
    begin
      super
    rescue ActiveRecord::Deadlocked
      raise if with_connection(&:transaction_open?) || n_retries >= MAX_DEADLOCK_RETRIES
      n_retries += 1
      sleep(rand * 0.01 * n_retries) # otherwise the same transactions will just collide again
      retry
    end
  end
end
