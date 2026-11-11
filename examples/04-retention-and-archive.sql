-- 04-retention-and-archive.sql
-- Retention that keeps the data: expired partitions are EXCHANGEd into plain tables in an archive
-- schema, and the empty partition is dropped.
-- Needs: mysql_partman installed (dist/mysql_partman--0.9.0.sql).
-- Run:   mysql < examples/04-retention-and-archive.sql
-- Creates schemas partman_example_4 and partman_example_4_archive and drops both at the end.

DROP SCHEMA IF EXISTS partman_example_4;
DROP SCHEMA IF EXISTS partman_example_4_archive;
CREATE SCHEMA partman_example_4;
CREATE SCHEMA partman_example_4_archive;

CREATE TABLE partman_example_4.audit (
  id         BIGINT NOT NULL AUTO_INCREMENT,
  created_at DATETIME NOT NULL,
  what       VARCHAR(50),
  PRIMARY KEY (id, created_at)
);

-- Start 10 days back so there is something old to expire.
SET @opts = CONCAT('{"premake": 3, "start_partition": "',
                   DATE_FORMAT(CURDATE() - INTERVAL 10 DAY, '%Y-%m-%d'), '"}');
CALL partman.create_partition('partman_example_4.audit', 'created_at', '1 day', CAST(@opts AS JSON));

INSERT INTO partman_example_4.audit (created_at, what) VALUES
  (NOW() - INTERVAL 9 DAY, 'old a'), (NOW() - INTERVAL 8 DAY, 'old b'), (NOW(), 'today');

-- Keep 5 days, archive the rest.
UPDATE partman.part_config
   SET retention = '5 day', retention_keep_table = 1, retention_schema = 'partman_example_4_archive'
 WHERE table_schema = 'partman_example_4' AND table_name = 'audit';

CALL partman.drop_partition_time('partman_example_4.audit', NULL, NULL, NULL, 1);   -- dry run
CALL partman.drop_partition_time('partman_example_4.audit', NULL, NULL, NULL, 0);   -- real run

-- Archived partitions are plain tables named <table>_<partition>.
SELECT table_name, table_rows FROM information_schema.tables
 WHERE table_schema = 'partman_example_4_archive' ORDER BY table_name;
CALL partman.show_partitions('partman_example_4.audit', 'ASC');

-- In production, dump an archive table with bin/dump_partition.sh SCHEMA.TABLE, then drop it.

CALL partman.config_cleanup('partman_example_4.audit');
DROP SCHEMA partman_example_4;
DROP SCHEMA partman_example_4_archive;
