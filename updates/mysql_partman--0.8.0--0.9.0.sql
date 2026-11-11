-- mysql_partman 0.8.0 -> 0.9.0: one new table and a comment change. Apply, then install dist/mysql_partman--0.9.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.8.0--0.9.0.sql
-- Version 0.9.0 makes the install file and the test suite portable to MariaDB. part_config, part_log and
-- part_settings keep their layout; the only change to them is the comment of part_log.action, which now lists all
-- eleven actions the code writes (metadata only; no data is touched and no table is rebuilt).
-- The new table part_async_queue holds the jobs of partition_data_async. The install file creates it too, with
-- CREATE TABLE IF NOT EXISTS, so it also works if you install first.
-- The MODIFY repeats the full column definition, so it works on MySQL and MariaDB and running it twice is harmless:
-- there is nothing to guard and it never raises 'partman: update 0.8.0--0.9.0 already applied'
-- (bin/release-check.sh looks for that name).

USE partman;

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
