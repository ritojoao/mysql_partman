-- mysql_partman 0.8.0 -> 0.9.0: two new columns and two comment changes. Apply, then install
-- dist/mysql_partman--0.9.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.8.0--0.9.0.sql
-- part_config gains time_encoder and time_decoder (custom time encoder, partition method range_columns_custom),
-- after datetime_string and before created_at like a fresh install; adding them rebuilds part_config, a small
-- table. The comments of part_config.partition_method and part_log.action list the new method and all eleven
-- actions (metadata only).
-- Running the script twice is harmless: a column is added only when it is missing and each MODIFY repeats the full
-- column definition. So there is nothing to refuse and the script does not raise
-- 'partman: update 0.8.0--0.9.0 already applied' (tests/lint.sh and bin/release-check.sh look for that name).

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
