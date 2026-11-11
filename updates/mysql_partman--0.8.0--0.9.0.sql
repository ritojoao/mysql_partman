-- mysql_partman 0.8.0 -> 0.9.0: one comment change, two new tables, one new setting and one new index. Apply once, then
-- install dist/mysql_partman--0.9.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.8.0--0.9.0.sql
-- Version 0.9.0 makes the install file and the test suite portable to MariaDB. part_config keeps its layout. part_log
-- keeps its columns; the comment of part_log.action now lists all eleven actions the code writes (metadata only; no
-- data is touched and no table is rebuilt) and the new index ix_config_run serves the status view (see below). The new
-- table part_async_queue holds the jobs of partition_data_async, the new table part_throttle holds the external
-- throttle flag, and the new setting test_hooks (off) gates the test hooks;
-- the routines come with the install file.
-- The guard below refuses a second run, with 'partman: update 0.8.0--0.9.0 already applied' (bin/release-check.sh
-- looks for that name). It looks at the index, which is the last step: a run that stopped before it can be repeated,
-- because every earlier step (MODIFY with the full column definition, CREATE TABLE IF NOT EXISTS, INSERT IGNORE) is
-- harmless to run again.

USE partman;

DROP PROCEDURE IF EXISTS _guard;

DELIMITER $$

CREATE PROCEDURE _guard()
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.STATISTICS
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_log'
                AND INDEX_NAME = 'ix_config_run') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: update 0.8.0--0.9.0 already applied';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                  WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                    AND COLUMN_NAME = 'datetime_string') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--0.6.0--0.7.0.sql first';
  END IF;
END$$

DELIMITER ;

CALL _guard();
DROP PROCEDURE _guard;

-- Comment only (no layout change): part_log.action lists every action.
ALTER TABLE part_log
  MODIFY COLUMN action VARCHAR(32) NOT NULL COMMENT 'create_parent, create_partition, premake, retention, check_pmax, analyze, gap_fill, partition_data, undo, config_cleanup, maintenance';

-- Jobs of partition_data_async.
CREATE TABLE IF NOT EXISTS part_async_queue (
  id           BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  table_schema VARCHAR(64)  NOT NULL,
  table_name   VARCHAR(64)  NOT NULL,
  options      JSON         NULL COMMENT 'options passed to partition_data_proc (pmax drain)',
  status       ENUM('pending','running','done','failed','cancelled') NOT NULL DEFAULT 'pending',
  requested_at DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  started_at   DATETIME     NULL,
  finished_at  DATETIME     NULL,
  runs         INT UNSIGNED NOT NULL DEFAULT 0 COMMENT 'times the worker started this job',
  message      TEXT         NULL COMMENT 'last outcome: error text of a failed job',
  KEY ix_status (status, id)
) ENGINE = InnoDB;

-- The external throttle flag read by partition_data_proc and undo_partition_proc (same definition as sql/tables/part_throttle.sql).
CREATE TABLE IF NOT EXISTS part_throttle (
  id         TINYINT UNSIGNED NOT NULL PRIMARY KEY,
  reason     VARCHAR(255) NOT NULL,
  set_at     DATETIME     NOT NULL,
  expires_at DATETIME     NULL COMMENT 'NULL = until throttle_clear',
  set_by     VARCHAR(128) NULL,
  CONSTRAINT ck_part_throttle_id CHECK (id = 1)
) ENGINE = InnoDB;

-- The setting that gates the test hooks (same row as sql/tables/part_settings.sql); off unless an administrator turns it on.
INSERT IGNORE INTO part_settings (name, value, description) VALUES
  ('test_hooks', 'off', 'on = the test hooks (session variables partman_test_*) are honoured; for the test suite only');

-- Last step, and the one the guard looks at. The status view looks up part_log by config_id (latest run_id, and rows of
-- one status in the last 24 hours); no index began with config_id, so each lookup read the whole table. One index
-- serves them all: config_id and run_id give the latest run, status and logged_at make the 24 hour counts
-- covering. The key already exists in a fresh 0.9.0 install (sql/tables/part_log.sql).
ALTER TABLE part_log ADD KEY ix_config_run (config_id, run_id, status, logged_at);
