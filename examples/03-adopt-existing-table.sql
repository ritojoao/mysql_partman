-- 03-adopt-existing-table.sql
-- Adopt a table that is already partitioned by RANGE COLUMNS with a pmax partition,
-- then move rows that sit in pmax into their own partitions with partition_data_proc,
-- first the default way (REORGANIZE slices), then {"method":"stage"} (no long block).
-- Needs: mysql_partman installed (dist/mysql_partman--0.8.0.sql).
-- Run:   mysql < examples/03-adopt-existing-table.sql
-- Creates schema partman_example_3 and drops it at the end.

DROP SCHEMA IF EXISTS partman_example_3;
CREATE SCHEMA partman_example_3;

-- An existing table: one partition up to the end of the current month, and pmax.
SET @bound = DATE_FORMAT(DATE_ADD(CURDATE(), INTERVAL 1 MONTH), '%Y-%m-01');
SET @ddl = CONCAT(
  'CREATE TABLE partman_example_3.logs (',
  ' id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, msg VARCHAR(100),',
  ' PRIMARY KEY (id, created_at))',
  ' PARTITION BY RANGE COLUMNS (created_at) (',
  ' PARTITION p_old VALUES LESS THAN (''', @bound, '''),',
  ' PARTITION pmax VALUES LESS THAN (MAXVALUE))');
PREPARE s FROM @ddl;
EXECUTE s;
DEALLOCATE PREPARE s;

INSERT INTO partman_example_3.logs (created_at, msg) VALUES (NOW(), 'current month');

-- Adopt it: the layout is kept, maintenance fills in the premake.
CALL partman.create_parent('partman_example_3.logs', 'created_at', 'time', '1 month', 2);
CALL partman.show_partitions('partman_example_3.logs', 'ASC');

-- Rows arrive far beyond the last partition and land in pmax.
INSERT INTO partman_example_3.logs (created_at, msg)
SELECT DATE_ADD(CURDATE(), INTERVAL 6 MONTH) + INTERVAL n DAY, 'far future'
  FROM (SELECT 0 AS n UNION ALL SELECT 1 UNION ALL SELECT 40 UNION ALL SELECT 80) t;
CALL partman.check_default(1);     -- lists the table with rows in pmax

-- 1) Default: create the partitions for those rows in bounded REORGANIZE slices.
CALL partman.partition_data_proc('partman_example_3.logs', NULL, '{"batch_size": 1000}');
CALL partman.check_default(1);     -- empty now
CALL partman.show_partitions('partman_example_3.logs', 'ASC');

-- 2) The same with the stage method: rows go out through a staging table and come back.
INSERT INTO partman_example_3.logs (created_at, msg)
VALUES (DATE_ADD(CURDATE(), INTERVAL 12 MONTH), 'even further');
CALL partman.partition_data_proc('partman_example_3.logs', NULL, '{"method": "stage", "batch_size": 1000}');
CALL partman.check_default(1);

SELECT COUNT(*) AS rows_kept FROM partman_example_3.logs;   -- 6 rows

CALL partman.config_cleanup('partman_example_3.logs');
DROP SCHEMA partman_example_3;
