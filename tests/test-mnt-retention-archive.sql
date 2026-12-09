-- Retention archive paths: keep_table 0/1, retention_schema, a name over 64 characters, an archive table left by an
-- interrupted run (reused when empty, refused when it holds rows), keep_index = 0, and a partition of 50000 rows
-- whose archive holds exactly the rows of the partition (pg_partman #824, #864, #773).
CALL tap.plan(30);
CALL tap.set_now('2026-11-01 12:00:00');
SET @partman_quiet = 1;

-- keep_table = 0: the partition and its rows are dropped, no archive table appears
CREATE TABLE t.d0 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.d0', 'c', '1 day', '{"premake": 1}');
INSERT INTO t.d0 (c) VALUES ('2026-11-01 05:00:00'), ('2026-11-01 06:00:00'), ('2026-11-04 06:00:00');
CALL tap.set_now('2026-11-05 12:00:00');
CALL partman.run_maintenance_table('t.d0', NULL, 0);
CALL partman.drop_partition('t.d0', '{"retention": "2 days", "keep_table": 0}');
CALL tap.hasnt_partition('t', 'd0', 'p20261101', 'keep_table 0: partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA IN (''t'', ''t_archive'') AND TABLE_NAME LIKE ''d0\\_p%''', '0', 'keep_table 0: no archive table');
CALL tap.query_is('SELECT COUNT(*) FROM t.d0', '1', 'keep_table 0: only the recent row is left');

-- keep_table = 1, no schema: the archive table sits next to the table
CREATE TABLE t.k1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, v VARCHAR(20), PRIMARY KEY (id, c), KEY ix_v (v));
CALL tap.set_now('2026-11-01 12:00:00');
CALL partman.create_partition('t.k1', 'c', '1 day', '{"premake": 1}');
INSERT INTO t.k1 (c, v) VALUES ('2026-11-01 05:00:00', 'a'), ('2026-11-01 06:00:00', 'b'), ('2026-11-04 06:00:00', 'c');
CALL tap.set_now('2026-11-05 12:00:00');
CALL partman.run_maintenance_table('t.k1', NULL, 0);
CALL partman.drop_partition('t.k1', '{"retention": "2 days", "keep_table": 1}');
CALL tap.hasnt_partition('t', 'k1', 'p20261101', 'keep_table 1: partition gone from the table');
CALL tap.query_is('SELECT COUNT(*) FROM t.k1_p20261101', '2', 'keep_table 1: its rows are in t.k1_p20261101');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''k1_p20261101'' AND PARTITION_NAME IS NOT NULL', '0', 'the archive table is not partitioned');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''k1_p20261101'' AND INDEX_NAME = ''ix_v''', '1', 'keep_index not given: the secondary index stays on the archive');

-- retention_schema and keep_index 0
CALL partman.drop_partition('t.k1', '{"retention": "1 day", "keep_table": 1, "retention_schema": "t_archive", "keep_index": 0}');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.k1_p20261103', '0', 'retention_schema: archive table in t_archive');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = ''t_archive'' AND TABLE_NAME = ''k1_p20261103'' AND INDEX_NAME = ''ix_v''', '0', 'keep_index 0: the secondary index is dropped from the archive');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = ''t_archive'' AND TABLE_NAME = ''k1_p20261103'' AND INDEX_NAME = ''PRIMARY''', '2', 'the primary key stays');
CALL tap.throws_ok('CALL partman.drop_partition(''t.k1'', ''{"retention": "1 day", "keep_table": 1, "retention_schema": "no_such_schema"}'')', 'no_such_schema', 'a retention_schema that does not exist is refused with its name');
CALL tap.has_partition('t', 'k1', 'p20261104', 'the recent partition is untouched after the refusal');

-- archive left by an interrupted run: empty and the same shape -> reused
CREATE TABLE t.i1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL tap.set_now('2026-11-01 12:00:00');
CALL partman.create_partition('t.i1', 'c', '1 day', '{"premake": 1}');
INSERT INTO t.i1 (c) VALUES ('2026-11-01 05:00:00'), ('2026-11-01 06:00:00');
CALL tap.set_now('2026-11-05 12:00:00');
CALL partman.run_maintenance_table('t.i1', NULL, 0);
CREATE TABLE t_archive.i1_p20261101 LIKE t.i1;
ALTER TABLE t_archive.i1_p20261101 REMOVE PARTITIONING;
CALL tap.lives_ok('CALL partman.drop_partition(''t.i1'', ''{"retention": "2 days", "keep_table": 1, "retention_schema": "t_archive"}'')', 'empty archive from an interrupted run: retention completes');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.i1_p20261101', '2', 'the leftover archive table received the rows');
CALL tap.hasnt_partition('t', 'i1', 'p20261101', 'and the partition was dropped');

-- archive left by an interrupted run that already holds rows -> refused, nothing lost
CREATE TABLE t.i2 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL tap.set_now('2026-11-01 12:00:00');
CALL partman.create_partition('t.i2', 'c', '1 day', '{"premake": 1}');
INSERT INTO t.i2 (c) VALUES ('2026-11-01 05:00:00'), ('2026-11-01 06:00:00');
CALL tap.set_now('2026-11-05 12:00:00');
CALL partman.run_maintenance_table('t.i2', NULL, 0);
CREATE TABLE t_archive.i2_p20261101 LIKE t.i2;
ALTER TABLE t_archive.i2_p20261101 REMOVE PARTITIONING;
INSERT INTO t_archive.i2_p20261101 (c) VALUES ('2026-10-31 01:00:00');
CALL tap.throws_ok('CALL partman.drop_partition(''t.i2'', ''{"retention": "2 days", "keep_table": 1, "retention_schema": "t_archive"}'')', 'already exists and holds rows', 'archive table with rows: refused');
CALL tap.has_partition('t', 'i2', 'p20261101', 'the partition is kept');
CALL tap.query_is('SELECT COUNT(*) FROM t.i2 WHERE c < ''2026-11-02''', '2', 'its rows are intact');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.i2_p20261101', '1', 'and so is the leftover archive');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''i2'' AND action = ''retention'' AND status = ''error''', '1', 'one retention error logged for the table');

-- name over 64 characters: a shortened unique archive name
CREATE TABLE t.`long_table_name_for_archive_test_0123456789_0123456789_abcde` (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL tap.set_now('2026-11-01 12:00:00');
CALL partman.create_partition('t.long_table_name_for_archive_test_0123456789_0123456789_abcde', 'c', '1 day', '{"premake": 1}');
INSERT INTO t.long_table_name_for_archive_test_0123456789_0123456789_abcde (c) VALUES ('2026-11-01 05:00:00'), ('2026-11-02 05:00:00');
CALL tap.set_now('2026-11-05 12:00:00');
CALL partman.run_maintenance_table('t.long_table_name_for_archive_test_0123456789_0123456789_abcde', NULL, 0);
CALL tap.lives_ok('CALL partman.drop_partition(''t.long_table_name_for_archive_test_0123456789_0123456789_abcde'', ''{"retention": "2 days", "keep_table": 1}'')', 'long table name: retention with archive');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME LIKE ''long\\_table\\_name%\\_p2026110_'' AND CHAR_LENGTH(TABLE_NAME) <= 64', '2', 'two archive tables with names of at most 64 characters');
CALL tap.query_is('SELECT COUNT(DISTINCT TABLE_NAME) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME LIKE ''long\\_table\\_name%\\_p2026110_''', '2', 'and they are distinct');
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND CHAR_LENGTH(TABLE_NAME) = 64 AND TABLE_NAME LIKE ''long%'') + 0', '2', 'archive names use the 64 character limit');

-- 50000 rows in one partition: archive with keep_index = 0 holds the same rows
CREATE TABLE t.big (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, v INT NOT NULL, w VARCHAR(30) NOT NULL, PRIMARY KEY (id, c), KEY ix_v (v), KEY ix_w (w));
CALL tap.set_now('2026-11-01 12:00:00');
CALL partman.create_partition('t.big', 'c', '1 day', '{"premake": 1}');
CREATE TABLE t.nums (n INT NOT NULL PRIMARY KEY);
INSERT INTO t.nums VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9);
INSERT INTO t.big (c, v, w)
  SELECT '2026-11-01 00:00:00' + INTERVAL ((a.n + 10 * b.n + 100 * c.n + 1000 * d.n + 10000 * e.n) MOD 80000) SECOND,
         a.n + 10 * b.n + 100 * c.n, CONCAT('row-', a.n + 10 * b.n + 100 * c.n + 1000 * d.n + 10000 * e.n)
    FROM t.nums a, t.nums b, t.nums c, t.nums d, t.nums e
   WHERE a.n + 10 * b.n + 100 * c.n + 1000 * d.n + 10000 * e.n < 50000;
INSERT INTO t.big (c, v, w) VALUES ('2026-11-04 06:00:00', 1, 'recent');
SET @n_part = (SELECT COUNT(*) FROM t.big PARTITION (p20261101));
SET @sum_part = (SELECT SUM(id) + SUM(v) FROM t.big PARTITION (p20261101));
CALL tap.query_is('SELECT @n_part', '50000', 'setup: 50000 rows in p20261101');
CALL tap.set_now('2026-11-05 12:00:00');
CALL partman.run_maintenance_table('t.big', NULL, 0);
CALL tap.lives_ok('CALL partman.drop_partition(''t.big'', ''{"retention": "2 days", "keep_table": 1, "retention_schema": "t_archive", "keep_index": 0}'')', '50k-row partition archived');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.big_p20261101', '50000', 'archive row count equals the partition');
CALL tap.query_is('SELECT SUM(id) + SUM(v) = @sum_part FROM t_archive.big_p20261101', '1', 'archive content checksum equals the partition');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = ''t_archive'' AND TABLE_NAME = ''big_p20261101'' AND INDEX_NAME IN (''ix_v'', ''ix_w'')', '0', 'secondary indexes dropped from the archive');
CALL tap.query_is('SELECT COUNT(*) FROM t.big', '1', 'the table keeps only the recent row');
CALL tap.finish();
