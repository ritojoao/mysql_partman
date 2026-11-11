-- mysql_partman 0.8.0 -> 0.9.0: one comment change and one new table. Apply, then install dist/mysql_partman--0.9.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.8.0--0.9.0.sql
-- Version 0.9.0 makes the install file and the test suite portable to MariaDB. part_config and part_log keep their
-- layout; the only change is the comment of part_log.action, which now lists all eleven actions the code writes
-- (metadata only; no data is touched and no table is rebuilt). The new table part_throttle holds the external throttle
-- flag (CREATE TABLE IF NOT EXISTS, so running the script twice is harmless); the routines come with the install file.
-- The MODIFY repeats the full column definition, so it works on MySQL and MariaDB and running it twice is harmless:
-- there is nothing to guard and it never raises 'partman: update 0.8.0--0.9.0 already applied'
-- (bin/release-check.sh looks for that name).

USE partman;

-- Comment only (no layout change): part_log.action lists every action.
ALTER TABLE part_log
  MODIFY COLUMN action VARCHAR(32) NOT NULL COMMENT 'create_parent, create_partition, premake, retention, check_pmax, analyze, gap_fill, partition_data, undo, config_cleanup, maintenance';

-- The external throttle flag read by partition_data_proc and undo_partition_proc (same definition as sql/tables/part_throttle.sql).
CREATE TABLE IF NOT EXISTS part_throttle (
  id         TINYINT UNSIGNED NOT NULL PRIMARY KEY,
  reason     VARCHAR(255) NOT NULL,
  set_at     DATETIME     NOT NULL,
  expires_at DATETIME     NULL COMMENT 'NULL = until throttle_clear',
  set_by     VARCHAR(128) NULL,
  CONSTRAINT ck_part_throttle_id CHECK (id = 1)
) ENGINE = InnoDB;
