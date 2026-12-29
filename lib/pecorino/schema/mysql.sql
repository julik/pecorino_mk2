-- The default collations are case-insensitive, but the bucket keys are not
CREATE TABLE pecorino_leaky_buckets (
  `key` VARCHAR(255) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL PRIMARY KEY,
  level DOUBLE NOT NULL,
  last_touched_at DATETIME(6) NOT NULL,
  may_be_deleted_after DATETIME(6) NOT NULL,
  INDEX index_pecorino_leaky_buckets_on_may_be_deleted_after (may_be_deleted_after)
) ENGINE=InnoDB;

CREATE TABLE pecorino_blocks (
  `key` VARCHAR(255) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL PRIMARY KEY,
  blocked_until DATETIME(6) NOT NULL,
  INDEX index_pecorino_blocks_on_blocked_until (blocked_until)
) ENGINE=InnoDB;
