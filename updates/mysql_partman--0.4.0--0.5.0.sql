-- mysql_partman 0.4.0 -> 0.5.0: table changes. Apply once, then install dist/mysql_partman--0.5.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.4.0--0.5.0.sql
-- Existing rows keep their values and get the defaults of the new columns: partition_method
-- 'range_columns', epoch 'none', has_pmax 1, time_zone NULL. Nothing changes for them.

USE partman;

DROP PROCEDURE IF EXISTS _guard;

DELIMITER $$

CREATE PROCEDURE _guard()
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.COLUMNS
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                AND COLUMN_NAME = 'partition_method') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: update 0.4.0--0.5.0 already applied';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                  WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                    AND COLUMN_NAME = 'maintenance_last_run') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--0.2.0--0.3.0.sql first';
  END IF;
END$$

DELIMITER ;

CALL _guard();
DROP PROCEDURE _guard;

ALTER TABLE part_config
  ADD COLUMN partition_method VARCHAR(32) NOT NULL DEFAULT 'range_columns' COMMENT 'range_columns, range_unix_timestamp, range_int_epoch, range_to_days, range_to_seconds, range_year, range_columns_uuid7, list_columns' AFTER partition_type,
  ADD COLUMN epoch VARCHAR(16) NOT NULL DEFAULT 'none' COMMENT 'none, seconds, milliseconds, microseconds, nanoseconds' AFTER partition_interval,
  ADD COLUMN has_pmax TINYINT(1) NOT NULL DEFAULT 1 COMMENT '1 = the last partition is pmax VALUES LESS THAN (MAXVALUE); 0 = no catch-all, grown by ADD PARTITION (option pmax false, LIST)' AFTER date_trunc_interval,
  ADD COLUMN time_zone VARCHAR(64) NULL COMMENT 'TIMESTAMP tables: session time_zone the boundaries were computed in; maintenance uses it' AFTER has_pmax;
