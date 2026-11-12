-- mysql_partman 0.8.0 -> 0.9.0: three column comment changes, two new columns, two new tables, two new settings,
-- three settings descriptions reworded, one new index. Apply once, then install dist/mysql_partman--0.9.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.8.0--0.9.0.sql
-- Version 0.9.0 makes the install file and the test suite portable to MariaDB. part_config gains
-- time_encoder and time_decoder (custom time encoder, partition method range_columns_custom), after datetime_string
-- and before created_at like a fresh install; adding them rebuilds part_config, a small table. The comment of
-- part_config.partition_method lists the new method, and the comment of part_config.partition_interval lists the
-- unit second (accepted since 0.7.0). part_log keeps its columns; the comment of part_log.action now
-- lists all eleven actions the code writes (metadata only) and the new index ix_config_run serves the status view
-- (see below). The new
-- table part_async_queue holds the jobs of partition_data_async, the new table part_throttle holds the external
-- throttle flag, the new setting test_hooks (off) gates the test hooks, and the new setting schema_lock_wait (60) is the number of
-- seconds run_maintenance_schema waits before it skips. Three UPDATE statements reword the descriptions of the
-- settings analyze, maintenance_wait and default_premake (the values stay);
-- the routines come with the install file.
-- The guard below first refuses a server older than MySQL 8.0 or MariaDB 10.11, with the message of sql/guards.sql.
-- Then it refuses the sql_mode values ORACLE and NO_BACKSLASH_ESCAPES. Then it refuses a second run, with 'partman: update 0.8.0--0.9.0 already applied' (bin/release-check.sh
-- looks for that name). It looks at the index, which is the last step: a run that stopped before it can be repeated,
-- because every earlier step (ADD COLUMN only when missing, MODIFY with the full column definition, CREATE TABLE IF
-- NOT EXISTS, INSERT IGNORE) is
-- harmless to run again. The dist install is also refused when part_log lacks ix_config_run (a run that stopped
-- before the index); the fix is to run this update again.

USE partman;

DROP PROCEDURE IF EXISTS _guard;

DELIMITER $$

CREATE PROCEDURE _guard()
BEGIN
  DECLARE v_ver VARCHAR(100);
  DECLARE v_major INT;
  DECLARE v_minor INT;
  SET v_ver = VERSION();
  IF v_ver LIKE '5.5.5-%' THEN
    SET v_ver = SUBSTRING(v_ver, 7);
  END IF;
  SET v_major = CAST(SUBSTRING_INDEX(v_ver, '.', 1) AS UNSIGNED);
  SET v_minor = CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(v_ver, '.', 2), '.', -1) AS UNSIGNED);
  IF (VERSION() LIKE '%MariaDB%' AND (v_major < 10 OR (v_major = 10 AND v_minor < 11)))
     OR (VERSION() NOT LIKE '%MariaDB%' AND v_major < 8) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: requires MySQL 8.0+ or MariaDB 10.11+';
  END IF;
  IF @@SESSION.sql_mode LIKE '%ORACLE%' OR @@SESSION.sql_mode LIKE '%NO_BACKSLASH_ESCAPES%' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: install needs a sql_mode without ORACLE and NO_BACKSLASH_ESCAPES';
  END IF;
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

-- The two columns of the custom time encoder, each added only when it is missing.
DROP PROCEDURE IF EXISTS _partman_update_090;
DELIMITER $$
CREATE PROCEDURE _partman_update_090()
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                  WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'time_encoder') THEN
    ALTER TABLE part_config
      ADD COLUMN time_encoder VARCHAR(140) NULL COMMENT 'schema.function: instant to bound text (range_columns_custom); NULL = built-in' AFTER datetime_string;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                  WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'time_decoder') THEN
    ALTER TABLE part_config
      ADD COLUMN time_decoder VARCHAR(140) NULL COMMENT 'schema.function: bound text to instant (range_columns_custom); NULL = built-in' AFTER time_encoder;
  END IF;
END$$
DELIMITER ;
CALL _partman_update_090();
DROP PROCEDURE _partman_update_090;

-- Comment only: part_config.partition_method lists range_columns_custom.
ALTER TABLE part_config
  MODIFY COLUMN partition_method VARCHAR(32) NOT NULL DEFAULT 'range_columns' COMMENT 'range_columns, range_unix_timestamp, range_int_epoch, range_to_days, range_to_seconds, range_year, range_columns_uuid7, range_columns_uuid7_text, range_columns_uuid1, range_columns_text, range_columns_custom, list_columns';

-- Comment only: part_config.partition_interval lists the unit second.
ALTER TABLE part_config
  MODIFY COLUMN partition_interval VARCHAR(32) NOT NULL COMMENT '''<n> <unit>'' (second, minute, hour, day, week, month, year) or an integer for id';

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
  resumes      TINYINT UNSIGNED NOT NULL DEFAULT 0 COMMENT 'times a worker took this job over from a worker that stopped during the run',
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
  ('test_hooks', 'off', 'on = the test hooks (session variables partman_test_*) are honoured; for the test suite only'),
  ('schema_lock_wait', '60', 'seconds run_maintenance_schema waits for another maintenance run before it skips');

-- Three older rows get the wording of a fresh install (the values stay as the administrator set them).
UPDATE part_settings SET description = 'on = analyze the partition that has just stopped being current (ALTER TABLE ... ANALYZE PARTITION) after maintenance creates partitions; part_config.analyze_new_partition and the p_analyze argument override it' WHERE name = 'analyze';
UPDATE part_settings SET description = 'seconds to sleep between tables during run_maintenance' WHERE name = 'maintenance_wait';
UPDATE part_settings SET description = 'premake used by create_parent and create_partition when none is given' WHERE name = 'default_premake';

-- Last step, and the one the guard looks at. The status view looks up part_log by config_id (latest run_id, and rows of
-- one status in the last 24 hours); no index began with config_id, so each lookup read the whole table. One index
-- serves them all: config_id and run_id give the latest run, status and logged_at make the 24 hour counts
-- covering. The key already exists in a fresh 0.9.0 install (sql/tables/part_log.sql).
ALTER TABLE part_log ADD KEY ix_config_run (config_id, run_id, status, logged_at);
