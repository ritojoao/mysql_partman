-- mysql_partman 1.0.0 -> 1.1.0: three new part_config columns, one new table, a comment change in part_log.
-- Apply once, then install dist/mysql_partman--1.1.0.sql (the new routines export_partition, export_pending and
-- record_export, the internal _export_* routines and the cold tier step of run_maintenance come with the install file).
--   mysql -u root -p < updates/mysql_partman--1.0.0--1.1.0.sql
-- Version 1.1.0 adds the cold tier (docs/design_tiered_storage.md). part_config gains export_target, export_format and
-- export_warm_retention, after created_at (new columns are always trailing); adding them rebuilds part_config, a small
-- table. The new table part_export is the manifest of the exported partitions. The comment of part_log.action lists
-- the new actions export, export_drop and restore (metadata only).
-- The guard below first refuses a server older than MySQL 8.0 or MariaDB 10.11, with the message of sql/guards.sql.
-- Then it refuses the sql_mode values ORACLE and NO_BACKSLASH_ESCAPES. Then it refuses a second run, with
-- 'partman: update 1.0.0--1.1.0 already applied' (bin/release-check.sh looks for that name). It looks at the table
-- part_export, which is the last step: a run that stopped before it can be repeated, because every earlier step
-- (ADD COLUMN only when missing, MODIFY with the full column definition, CREATE TABLE IF NOT EXISTS) is harmless to run
-- again. The dist install is also refused when part_config lacks export_warm_retention; the fix is to run this update.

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
  IF EXISTS (SELECT 1 FROM information_schema.TABLES
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_export') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: update 1.0.0--1.1.0 already applied';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                  WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                    AND COLUMN_NAME = 'time_decoder') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--0.8.0--0.9.0.sql first';
  END IF;
END$$

DELIMITER ;

CALL _guard();
DROP PROCEDURE _guard;

-- The three columns of the cold tier, each added only when it is missing.
DROP PROCEDURE IF EXISTS _partman_update_110;
DELIMITER $$
CREATE PROCEDURE _partman_update_110()
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                  WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'export_target') THEN
    ALTER TABLE part_config
      ADD COLUMN export_target VARCHAR(512) NULL COMMENT 'cold tier: s3-<region>://bucket/prefix or file:///dir/prefix; NULL = no cold tier' AFTER created_at;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                  WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'export_format') THEN
    ALTER TABLE part_config
      ADD COLUMN export_format VARCHAR(8) NOT NULL DEFAULT 'csv' COMMENT 'csv or text' AFTER export_target;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                  WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'export_warm_retention') THEN
    ALTER TABLE part_config
      ADD COLUMN export_warm_retention VARCHAR(32) NULL COMMENT 'how long the archive table stays after its export is verified, e.g. 7 days; NULL = until dropped by hand' AFTER export_format;
  END IF;
END$$
DELIMITER ;
CALL _partman_update_110();
DROP PROCEDURE _partman_update_110;

-- Comment only (no layout change): part_log.action lists the new actions.
ALTER TABLE part_log
  MODIFY COLUMN action VARCHAR(32) NOT NULL COMMENT 'create_parent, create_partition, premake, retention, check_pmax, analyze, gap_fill, partition_data, undo, config_cleanup, maintenance, export, export_drop, restore';

-- Last step, and the one the guard looks at: the manifest of the cold tier (same definition as sql/tables/part_export.sql).
CREATE TABLE IF NOT EXISTS part_export (
  id             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  parent_schema  VARCHAR(64)   NOT NULL,
  parent_table   VARCHAR(64)   NOT NULL,
  partition_name VARCHAR(64)   NOT NULL,
  archive_schema VARCHAR(64)   NULL COMMENT 'NULL when the export read the live partition',
  archive_table  VARCHAR(64)   NULL,
  target_uri     VARCHAR(1024) NULL COMMENT 'object prefix or file path written',
  format         VARCHAR(8)    NOT NULL COMMENT 'csv, text, or the format a client script reported (parquet)',
  rows_table     BIGINT UNSIGNED NULL COMMENT 'COUNT(*) of the source before the export',
  rows_exported  BIGINT UNSIGNED NULL COMMENT 'rows the export reported (ROW_COUNT() or the script)',
  status         ENUM('exported','verified','failed') NOT NULL DEFAULT 'exported' COMMENT 'exported = started, not yet checked',
  error          TEXT          NULL,
  started_at     DATETIME      NOT NULL DEFAULT CURRENT_TIMESTAMP,
  finished_at    DATETIME      NULL,
  UNIQUE KEY uk_export (parent_schema, parent_table, partition_name, format),
  KEY ix_status (parent_schema, parent_table, status, finished_at)
) ENGINE = InnoDB;
