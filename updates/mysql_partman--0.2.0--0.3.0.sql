-- mysql_partman 0.2.0 -> 0.3.0: table changes. Apply once, then install dist/mysql_partman--0.3.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.2.0--0.3.0.sql
-- Existing rows keep their values; only the defaults of new rows change
-- (retention_keep_table now defaults to 1).

USE partman;

DROP PROCEDURE IF EXISTS _guard;

DELIMITER $$

CREATE PROCEDURE _guard()
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.COLUMNS
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                AND COLUMN_NAME = 'maintenance_last_run') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: update 0.2.0--0.3.0 already applied';
  END IF;
END$$

DELIMITER ;

CALL _guard();
DROP PROCEDURE _guard;

-- part_log first: the guard above looks at part_config, so that ALTER is the last step.
ALTER TABLE part_log
  ADD COLUMN run_id BIGINT UNSIGNED NULL COMMENT 'maintenance run that wrote the row' AFTER message,
  ADD KEY ix_run (run_id);

ALTER TABLE part_config
  MODIFY COLUMN control_type VARCHAR(64) NOT NULL COMMENT 'DATA_TYPE of control_column',
  MODIFY COLUMN partition_interval VARCHAR(32) NOT NULL COMMENT '''<n> <unit>'' (minute, hour, day, week, month, year) or an integer for id',
  ADD COLUMN offset_id BIGINT NOT NULL DEFAULT 0 COMMENT 'id partitions: shift of the first boundary' AFTER partition_interval,
  ADD COLUMN date_trunc_interval VARCHAR(16) NULL COMMENT 'time partitions: truncate the first boundary to this unit' AFTER offset_id,
  ADD COLUMN infinite_time_partitions TINYINT(1) NOT NULL DEFAULT 1 COMMENT '1 = keep creating partitions when there are no new rows' AFTER premake,
  ADD COLUMN pmax_repair_max_rows BIGINT UNSIGNED NOT NULL DEFAULT 100000 COMMENT 'largest pmax that maintenance repairs by itself' AFTER infinite_time_partitions,
  ALTER COLUMN retention_keep_table SET DEFAULT 1,
  ADD COLUMN retention_keep_index TINYINT(1) NOT NULL DEFAULT 1 COMMENT '0 = drop the indexes of archive tables' AFTER retention_keep_table,
  ADD COLUMN long_trx_threshold INT UNSIGNED NOT NULL DEFAULT 60 COMMENT 'seconds; transactions open longer than this make maintenance skip the table' AFTER lock_retry_sleep,
  ADD COLUMN maintenance_order INT NULL COMMENT 'lower runs first; NULL runs last' AFTER automatic_maintenance,
  ADD COLUMN analyze_new_partition TINYINT(1) NULL COMMENT 'NULL = follow the analyze setting' AFTER maintenance_order,
  RENAME COLUMN last_run_at TO maintenance_last_run;
