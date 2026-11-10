-- mysql_partman 0.5.0 -> 0.6.0: table changes. Apply once, then install dist/mysql_partman--0.6.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.5.0--0.6.0.sql
-- Existing rows keep their values and get the defaults of the new columns: undo_in_progress 0,
-- partition_data_in_progress 0, partition_data_position NULL. Nothing changes for them. The comment of
-- part_log.status gains `skipped` (metadata only).

USE partman;

DROP PROCEDURE IF EXISTS _guard;

DELIMITER $$

CREATE PROCEDURE _guard()
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.COLUMNS
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                AND COLUMN_NAME = 'partition_data_in_progress') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: update 0.5.0--0.6.0 already applied';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                  WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                    AND COLUMN_NAME = 'partition_method') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--0.4.0--0.5.0.sql first';
  END IF;
END$$

DELIMITER ;

CALL _guard();
DROP PROCEDURE _guard;

ALTER TABLE part_config
  ADD COLUMN undo_in_progress TINYINT(1) NOT NULL DEFAULT 0 COMMENT '1 = undo_partition_proc has not finished; maintenance skips the table' AFTER maintenance_last_run,
  ADD COLUMN partition_data_in_progress TINYINT(1) NOT NULL DEFAULT 0 COMMENT '1 = partition_data_proc has not finished; maintenance skips the table' AFTER undo_in_progress,
  ADD COLUMN partition_data_position JSON NULL COMMENT 'partition_data_proc: source table and last copied key, for resume' AFTER partition_data_in_progress;

-- Comment only (no layout change): part_log.status also holds 'skipped'.
ALTER TABLE part_log
  MODIFY COLUMN status VARCHAR(16) NOT NULL COMMENT 'ok, dry_run, retry, error, alert, skip, skipped';
