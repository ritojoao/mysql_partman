-- mysql_partman 0.6.0 -> 0.7.0: table changes. Apply once, then install dist/mysql_partman--0.7.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.6.0--0.7.0.sql
-- Existing rows keep their values and get NULL in the new columns (no subpartitions,
-- no DATA DIRECTORY, default partition names). Nothing changes for them.

USE partman;

DROP PROCEDURE IF EXISTS _guard;

DELIMITER $$

CREATE PROCEDURE _guard()
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.COLUMNS
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                AND COLUMN_NAME = 'datetime_string') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: update 0.6.0--0.7.0 already applied';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                  WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                    AND COLUMN_NAME = 'partition_data_in_progress') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--0.5.0--0.6.0.sql first';
  END IF;
END$$

DELIMITER ;

CALL _guard();
DROP PROCEDURE _guard;

ALTER TABLE part_config
  ADD COLUMN sub_partition_method VARCHAR(8)   NULL COMMENT 'hash or key: SUBPARTITION BY this; NULL = no subpartitions' AFTER partition_data_position,
  ADD COLUMN sub_partition_expr VARCHAR(255) NULL COMMENT 'expression for hash, column list for key' AFTER sub_partition_method,
  ADD COLUMN sub_partitions INT UNSIGNED NULL COMMENT 'SUBPARTITIONS n, the same in every partition' AFTER sub_partition_expr,
  ADD COLUMN partition_data_directory VARCHAR(255) NULL COMMENT 'DATA DIRECTORY clause of new partitions; NULL = none' AFTER sub_partitions,
  ADD COLUMN datetime_string VARCHAR(32) NULL COMMENT 'DATE_FORMAT pattern for time partition names; NULL = default per interval' AFTER partition_data_directory;

-- Comment only (no layout change): part_log.status also holds 'skipped'. A fresh 0.6.0 install has it;
-- one installed before that fix does not.
ALTER TABLE part_log
  MODIFY COLUMN status VARCHAR(16) NOT NULL COMMENT 'ok, dry_run, retry, error, alert, skip, skipped';

-- Option text_format: range_columns_text is a new partition_method, and epoch carries the key text_<format>.
-- Comments only (no layout change).
ALTER TABLE part_config
  MODIFY COLUMN partition_method VARCHAR(32)  NOT NULL DEFAULT 'range_columns' COMMENT 'range_columns, range_unix_timestamp, range_int_epoch, range_to_days, range_to_seconds, range_year, range_columns_uuid7, range_columns_uuid7_text, range_columns_uuid1, range_columns_text, list_columns',
  MODIFY COLUMN epoch VARCHAR(16)  NOT NULL DEFAULT 'none' COMMENT 'none, seconds, milliseconds, microseconds, nanoseconds; text_<format> for range_columns_text';
