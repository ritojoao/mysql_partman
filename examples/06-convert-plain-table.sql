-- 06-convert-plain-table.sql
-- Convert a plain table into a partitioned one: copy it into a new partitioned table with
-- partition_data_proc, swap the names with convert_cutover (which copies the last rows), then undo
-- the swap with the rollback option.
-- Needs: mysql_partman installed (dist/mysql_partman--1.2.0.sql).
-- Run:   mysql < examples/06-convert-plain-table.sql
-- Creates schema partman_example_6 and drops it at the end.

DROP SCHEMA IF EXISTS partman_example_6;
CREATE SCHEMA partman_example_6;

-- The plain table that takes the traffic.
CREATE TABLE partman_example_6.events (
  id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, payload VARCHAR(40),
  PRIMARY KEY (id)
);
-- 2000 rows spread over the last months.
INSERT INTO partman_example_6.events (created_at, payload)
SELECT NOW() - INTERVAL (1999 - n) * 2 HOUR, CONCAT('row ', n)
  FROM (SELECT a.d + 10 * b.d + 100 * c.d + 1000 * e.d AS n
          FROM (SELECT 0 d UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4
                UNION ALL SELECT 5 UNION ALL SELECT 6 UNION ALL SELECT 7 UNION ALL SELECT 8 UNION ALL SELECT 9) a,
               (SELECT 0 d UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4
                UNION ALL SELECT 5 UNION ALL SELECT 6 UNION ALL SELECT 7 UNION ALL SELECT 8 UNION ALL SELECT 9) b,
               (SELECT 0 d UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4
                UNION ALL SELECT 5 UNION ALL SELECT 6 UNION ALL SELECT 7 UNION ALL SELECT 8 UNION ALL SELECT 9) c,
               (SELECT 0 d UNION ALL SELECT 1) e) seq
 ORDER BY n;

-- The new table: same columns, the partition column added to the primary key.
CREATE TABLE partman_example_6.events_new LIKE partman_example_6.events;
ALTER TABLE partman_example_6.events_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);

-- Partition it by month, from the month of the oldest row.
SET @options = (SELECT JSON_OBJECT('start_partition', DATE_FORMAT(MIN(created_at), '%Y-%m-%d'), 'premake', 2)
                  FROM partman_example_6.events);
CALL partman.create_partition('partman_example_6.events_new', 'created_at', '1 month', @options);

-- Copy the rows in batches while the application keeps writing to events.
CALL partman.partition_data_proc('partman_example_6.events_new', 'partman_example_6.events', '{"batch_size": 1000}');

-- Rows written after the copy: convert_cutover copies them (the tail).
INSERT INTO partman_example_6.events (created_at, payload) VALUES (NOW(), 'late 1'), (NOW(), 'late 2');

-- Day D: see the plan, then swap. events is now the partitioned table, events_old the plain one.
CALL partman.convert_cutover('partman_example_6.events', 'partman_example_6.events_new', '{"dry_run": true}');
CALL partman.convert_cutover('partman_example_6.events', 'partman_example_6.events_new', NULL);
CALL partman.show_partitions('partman_example_6.events', 'ASC');

-- The way back: swap the names again. events is the plain table, events_new the partitioned one.
CALL partman.convert_cutover('partman_example_6.events', 'partman_example_6.events_new', '{"rollback": true}');
SELECT COUNT(*) AS rows_in_events FROM partman_example_6.events;   -- 2002 rows

CALL partman.config_cleanup('partman_example_6.events_new');
DROP SCHEMA partman_example_6;
