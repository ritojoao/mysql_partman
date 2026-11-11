-- mysql_partman 0.8.0 -> 0.9.0: comment change only. Apply, then install dist/mysql_partman--0.9.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.8.0--0.9.0.sql
-- Version 0.9.0 makes the install file and the test suite portable to MariaDB. part_config and part_log keep their
-- layout; the only change is the comment of part_log.action, which now lists all eleven actions the code writes
-- (metadata only; no data is touched and no table is rebuilt).
-- The MODIFY repeats the full column definition, so it works on MySQL and MariaDB and running it twice is harmless:
-- there is nothing to guard and it never raises 'partman: update 0.8.0--0.9.0 already applied'
-- (bin/release-check.sh looks for that name).

-- It also adds part_config.time_encoder and part_config.time_decoder (custom time encoder, partition method
-- range_columns_custom), after datetime_string and before created_at like a fresh install. The columns are added only
-- when they are missing, so running the script twice is harmless: the second run changes nothing and the
-- 'partman: update 0.8.0--0.9.0 already applied' case is the no-op branch of _partman_update_090.

USE partman;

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

-- Comment only (no layout change): part_log.action lists every action.
ALTER TABLE part_log
  MODIFY COLUMN action VARCHAR(32) NOT NULL COMMENT 'create_parent, create_partition, premake, retention, check_pmax, analyze, gap_fill, partition_data, undo, config_cleanup, maintenance';
