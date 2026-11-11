-- mysql_partman 0.8.0 -> 0.9.0: comment change only. Apply, then install dist/mysql_partman--0.9.0.sql.
--   mysql -u root -p < updates/mysql_partman--0.8.0--0.9.0.sql
-- Version 0.9.0 makes the install file and the test suite portable to MariaDB. part_config and part_log keep their
-- layout; the only change is the comment of part_log.action, which now lists all eleven actions the code writes
-- (metadata only; no data is touched and no table is rebuilt).
-- The MODIFY repeats the full column definition, so it works on MySQL and MariaDB and running it twice is harmless:
-- there is nothing to guard and it never raises 'partman: update 0.8.0--0.9.0 already applied'
-- (bin/release-check.sh looks for that name).

USE partman;

-- Comment only (no layout change): part_log.action lists every action.
ALTER TABLE part_log
  MODIFY COLUMN action VARCHAR(32) NOT NULL COMMENT 'create_parent, create_partition, premake, retention, check_pmax, analyze, gap_fill, partition_data, undo, config_cleanup, maintenance';
