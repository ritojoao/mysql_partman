-- 05-monitoring-queries.sql
-- The views and the log: what to look at after maintenance runs.
-- Needs: mysql_partman installed (dist/mysql_partman--1.3.0.sql).
-- Run:   mysql < examples/05-monitoring-queries.sql
-- Creates schema partman_example_5 and drops it at the end.

DROP SCHEMA IF EXISTS partman_example_5;
CREATE SCHEMA partman_example_5;

CREATE TABLE partman_example_5.metrics (
  id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v DOUBLE,
  PRIMARY KEY (id, created_at)
);
CALL partman.create_parent('partman_example_5.metrics', 'created_at', 'time', '1 day', 3);
CALL partman.run_maintenance_table('partman_example_5.metrics', NULL, 0);

SELECT partman.version() AS installed_version;

-- One row per managed table: partitions ahead, distance to the 8192 limit, last run and status, errors in the last 24 hours.
SELECT table_schema, table_name, premade, premake, partitions_left, last_status, errors_24h
  FROM partman.status WHERE table_schema = 'partman_example_5';

-- Tables with fewer partitions ahead than premake. A time table can show premade = premake - 1 between a period
-- boundary and the next maintenance run, so alert on a lower value such as premade <= 1. premade is NULL for
-- tables with a custom encoder.
SELECT table_schema, table_name, premade, premake
  FROM partman.status WHERE premade < premake ORDER BY premade;

-- Distance to the 8192-partition limit.
SELECT table_schema, table_name, partitions_left
  FROM partman.status ORDER BY partitions_left LIMIT 10;

-- Any table in error or alert.
SELECT table_schema, table_name, last_status, errors_24h
  FROM partman.status WHERE last_status IN ('error', 'alert') OR errors_24h > 0;

-- One row per partition (bounds, rows, size).
SELECT * FROM partman.partitions WHERE table_schema = 'partman_example_5';

-- The log of this table, newest first, and the whole last run.
SELECT logged_at, table_name, action, status, message
  FROM partman.part_log WHERE table_schema = 'partman_example_5' ORDER BY id DESC LIMIT 20;
SELECT * FROM partman.part_log
 WHERE run_id = (SELECT MAX(run_id) FROM partman.part_log) ORDER BY id;

-- Procedures that read without changing anything.
CALL partman.check_default(0);
CALL partman.show_partitions('partman_example_5.metrics', 'DESC');
CALL partman.show_partition_name('partman_example_5.metrics', DATE_FORMAT(NOW(), '%Y-%m-%d %H:%i:%s'));

CALL partman.config_cleanup('partman_example_5.metrics');
DROP SCHEMA partman_example_5;
