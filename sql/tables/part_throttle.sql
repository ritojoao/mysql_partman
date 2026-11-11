-- The external throttle flag: one row = on, no row = off, an expired row (expires_at <= UTC_TIMESTAMP()) = off.
-- id is always 1: throttle_set writes that row, and the CHECK keeps a hand-made insert to it too. set_at and
-- expires_at are UTC, so that a session with another time zone reads the same moment. A watcher of the async replicas
-- sets the flag with throttle_set and clears it with throttle_clear; partition_data_proc and undo_partition_proc pause
-- while it is on (see _load_check).
CREATE TABLE IF NOT EXISTS part_throttle (
  id         TINYINT UNSIGNED NOT NULL PRIMARY KEY,
  reason     VARCHAR(255) NOT NULL,
  set_at     DATETIME     NOT NULL,
  expires_at DATETIME     NULL COMMENT 'NULL = until throttle_clear',
  set_by     VARCHAR(128) NULL,
  CONSTRAINT ck_part_throttle_id CHECK (id = 1)
) ENGINE = InnoDB;
