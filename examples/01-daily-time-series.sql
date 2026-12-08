-- 01-daily-time-series.sql
-- Daily partitions on a DATETIME column: create_parent, premake, maintenance, retention.
-- Needs: mysql_partman installed (dist/mysql_partman--1.2.0.sql), a user with the privileges to create schemas.
-- Run:   mysql < examples/01-daily-time-series.sql
-- Creates schema partman_example_1 and drops it (and its config rows) at the end.

DROP SCHEMA IF EXISTS partman_example_1;
CREATE SCHEMA partman_example_1;

CREATE TABLE partman_example_1.events (
  id         BIGINT NOT NULL AUTO_INCREMENT,
  created_at DATETIME NOT NULL,
  payload    JSON,
  PRIMARY KEY (id, created_at)
);

-- Empty table: gets today plus 4 daily partitions ahead and a pmax catch-all.
CALL partman.create_parent('partman_example_1.events', 'created_at', 'time', '1 day', 4);
CALL partman.show_partitions('partman_example_1.events', 'ASC');

-- Rows land in today's partition.
INSERT INTO partman_example_1.events (created_at, payload)
VALUES (NOW(), '{"k": 1}'), (NOW(), '{"k": 2}');

-- More premake: raise it in the config and preview what maintenance would do (dry run).
UPDATE partman.part_config SET premake = 7
 WHERE table_schema = 'partman_example_1' AND table_name = 'events';
CALL partman.run_maintenance_table('partman_example_1.events', NULL, 1);

-- Do it now (the hourly event would do the same).
CALL partman.run_maintenance_table('partman_example_1.events', NULL, 0);
CALL partman.show_partitions('partman_example_1.events', 'ASC');

-- Retention: expire partitions older than 30 days, dropping them instead of archiving.
UPDATE partman.part_config
   SET retention = '30 day', retention_keep_table = 0
 WHERE table_schema = 'partman_example_1' AND table_name = 'events';
CALL partman.drop_partition_time('partman_example_1.events', NULL, NULL, NULL, 1);   -- dry run: lists what would go

SELECT table_name, partitions, premake, last_status
  FROM partman.status WHERE table_schema = 'partman_example_1';

-- Clean up: stop managing the table, then drop the schema.
CALL partman.config_cleanup('partman_example_1.events');
DROP SCHEMA partman_example_1;
