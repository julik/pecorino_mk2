-- All timestamps are seconds since epoch, since SQLite datetimes only have millisecond precision.
-- The columns are FLOAT and not REAL because ActiveRecord cannot dump REAL into schema.rb
CREATE TABLE pecorino_leaky_buckets (
  key TEXT NOT NULL PRIMARY KEY,
  level FLOAT NOT NULL,
  last_touched_at FLOAT NOT NULL,
  may_be_deleted_after FLOAT NOT NULL
);
CREATE INDEX index_pecorino_leaky_buckets_on_may_be_deleted_after ON pecorino_leaky_buckets (may_be_deleted_after);

CREATE TABLE pecorino_blocks (
  key TEXT NOT NULL PRIMARY KEY,
  blocked_until FLOAT NOT NULL
);
CREATE INDEX index_pecorino_blocks_on_blocked_until ON pecorino_blocks (blocked_until);
