-- undo_partition and undo_partition_proc on time partitions: REMOVE PARTITIONING at once, or the rows moved in
-- batches into an unpartitioned table with no partition dropped on the way, the stop and the resume, keep_partitions,
-- the empty-table fast path and the refusals
CALL tap.plan(52);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

-- ---- undo_partition -----------------------------------------------------------------------------
CREATE TABLE t.a (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.a', 'created_at', '1 day', '{"premake": 2}');
INSERT INTO t.a VALUES (1, '2026-11-10 01:00:00', 1), (2, '2026-11-11 01:00:00', 2), (3, '2026-11-12 01:00:00', 3);
CALL tap.lives_ok('CALL partman.undo_partition(''t.a'', 0)', 'undo_partition');
CALL tap.query_is('SELECT COUNT(*) FROM t.a', '3', 'rows kept');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''a'' AND PARTITION_NAME IS NOT NULL', '0', 'not partitioned');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''a''', '0', 'part_config row deleted');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''a'' AND action = ''undo'' AND status = ''ok'' AND statement LIKE ''%REMOVE PARTITIONING''', '1', 'logged with the statement');
CALL tap.throws_ok('CALL partman.undo_partition(''t.a'', 0)', '^partman: not managed', 'not managed anymore');

-- keep the configuration
CREATE TABLE t.k (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.k', 'created_at', '1 day', NULL);
CALL tap.lives_ok('CALL partman.undo_partition(''t.k'', 1)', 'undo_partition keeping the config');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''k''', '1', 'part_config row kept');
CALL tap.throws_ok('CALL partman.undo_partition(''t.k'', 1)', '^partman: table is not partitioned', 'second call: not partitioned');
CALL tap.throws_ok('CALL partman.undo_partition(NULL, 0)', '^partman: not managed', 'NULL table');

-- ---- undo_partition_proc ------------------------------------------------------------------------
CREATE TABLE t.b (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.b', 'created_at', '1 day', '{"premake": 2}');
INSERT INTO t.b SELECT n, TIMESTAMP('2026-11-09 06:00:00') + INTERVAL (n - 1) DAY, n
  FROM (SELECT a.N + b.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
                                          (SELECT 0 N UNION SELECT 1) b) x WHERE n <= 6;
-- 6 rows over 6 days plus two: the 11-09 row falls into the first partition, p20261110 (4 rows); 11-13 and 11-14 wait in pmax
INSERT INTO t.b VALUES (101, '2026-11-10 18:00:00', 101), (102, '2026-11-10 19:00:00', 102);
CREATE TABLE t.b_plain (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL tap.query_is('SELECT COUNT(*) FROM t.b', '8', '8 rows to move');

-- stop after two batches of 3
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.b'', ''t.b_plain'', ''{"batch_size": 3, "batches": 2}'')', 'two batches');
CALL tap.query_is('SELECT COUNT(*) FROM t.b_plain', '4', 'the oldest partition moved: 4 rows in 2 batches (3+1)');
CALL tap.query_is('SELECT COUNT(*) FROM t.b', '4', '4 rows left in the partitioned table');
CALL tap.query_is('SELECT undo_in_progress FROM partman.part_config WHERE table_name = ''b''', '1', 'undo marker set');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''b'' AND message LIKE ''stopped after 2 batches%''', '1', 'stop logged');
CALL tap.has_partition('t', 'b', 'p20261110', 'the emptied oldest partition is kept until the end');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''b'' AND action = ''undo'' AND statement LIKE ''%DROP PARTITION%''', '0', 'no partition dropped');

-- the table is off limits meanwhile
CALL tap.set_now('2026-11-14 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance while the undo marker is set');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''b'' AND action = ''maintenance'' AND status = ''skipped'' AND message LIKE ''%undo_partition_proc has not finished%''', '1', 'maintenance skipped it');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''b'' AND action IN (''premake'', ''retention'')', '0', 'maintenance changed nothing');
CALL tap.set_now('2026-11-10 12:00:00');
CALL tap.throws_ok('CALL partman.undo_partition(''t.b'', 0)', '^partman: partition_data_proc or undo_partition_proc has not finished', 'undo_partition refused');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.b'', ''t.b_plain'', NULL)', '^partman: undo_partition_proc has not finished', 'partition_data_proc refused');

-- resume to the end
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.b'', ''t.b_plain'', ''{"batch_size": 3}'')', 'resume');
CALL tap.query_is('SELECT COUNT(*) FROM t.b_plain', '8', 'all rows moved, none twice');
CALL tap.query_is('SELECT COUNT(*) FROM t.b', '0', 'the table is empty');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''b'' AND PARTITION_NAME IS NOT NULL', '0', 'partitioning removed');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''b''', '0', 'part_config row deleted');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''b'' AND action = ''undo'' AND message LIKE ''done: 4 rows moved in this run; partitioning removed%''', '1', 'done logged');
CALL tap.query_is('SELECT SUM(v) FROM t.b_plain', '224', 'values intact');
CALL tap.query_is('SELECT @@SESSION.lock_wait_timeout = @@GLOBAL.lock_wait_timeout', '1', 'lock_wait_timeout restored');

-- keep_partitions: the table stays partitioned and empty, the config goes
CREATE TABLE t.c (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.c', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.c VALUES (1, '2026-11-10 01:00:00'), (2, '2026-11-11 01:00:00');
CREATE TABLE t.c_plain (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.c'', ''t.c_plain'', ''{"keep_partitions": true}'')', 'keep_partitions');
CALL tap.query_is('SELECT COUNT(*) FROM t.c_plain', '2', 'keep_partitions: rows moved');
CALL tap.partitions_are('t', 'c', 'p20261110,p20261111,pmax', 'keep_partitions: the partitions stay');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''c''', '0', 'keep_partitions: config row deleted');

-- empty table: NULL target, REMOVE PARTITIONING at once
CREATE TABLE t.e (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.e', 'created_at', '1 day', NULL);
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.e'', NULL, NULL)', 'empty table, no target');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''e'' AND PARTITION_NAME IS NOT NULL', '0', 'empty table: partitioning removed');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''e''', '0', 'empty table: config row deleted');

-- TIMESTAMP table, delete_source given as true
SET @old_tz = @@SESSION.time_zone;
SET SESSION time_zone = '+00:00';
CREATE TABLE t.ts (id BIGINT NOT NULL, ts TIMESTAMP NOT NULL, PRIMARY KEY (id, ts));
CALL partman.create_partition('t.ts', 'ts', '1 day', '{"premake": 1}');
INSERT INTO t.ts VALUES (1, '2026-11-10 03:00:00'), (2, '2026-11-11 03:00:00');
CREATE TABLE t.ts_plain (id BIGINT NOT NULL, ts TIMESTAMP NOT NULL, PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.ts'', ''t.ts_plain'', ''{"delete_source": true, "batch_size": 1}'')', 'TIMESTAMP table');
CALL tap.query_is('SELECT COUNT(*) FROM t.ts_plain', '2', 'TIMESTAMP: rows moved');
SET SESSION time_zone = @old_tz;

-- ---- refusals -----------------------------------------------------------------------------------
CREATE TABLE t.r (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.r', 'created_at', '1 day', NULL);
INSERT INTO t.r VALUES (1, '2026-11-10 01:00:00', 1);
CREATE TABLE t.r_ok (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.r'', NULL, NULL)', '^partman: target table required', 'rows and no target');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.r'', ''r_ok'', NULL)', '^partman: target table must be schema-qualified', 'unqualified target');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.r'', ''t.zzz'', NULL)', '^partman: target table not found', 'missing target');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.r'', ''t.r'', NULL)', '^partman: the target table is the managed table itself', 'target is the table');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.r'', ''t.r_ok'', ''{"delete_source": false}'')', '^partman: option delete_source cannot be false', 'delete_source false');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.r'', ''t.r_ok'', ''{"max_lag": 1}'')', '^partman: unknown option max_lag', 'unknown option');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.r'', ''t.r_ok'', ''{"batch_size": -1}'')', '^partman: option batch_size must be an integer', 'bad batch_size');
CREATE TABLE t.r_part (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at)) PARTITION BY HASH (id) PARTITIONS 2;
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.r'', ''t.r_part'', NULL)', '^partman: the target table must not be partitioned', 'partitioned target');
CREATE TABLE t.r_bad (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.r'', ''t.r_bad'', NULL)', '^partman: column v of r is missing in r_bad', 'column mismatch');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.nope'', ''t.r_ok'', NULL)', '^partman: not managed', 'not managed');
CALL tap.query_is('SELECT undo_in_progress FROM partman.part_config WHERE table_name = ''r''', '0', 'refusals leave no marker');
CALL tap.query_is('SELECT COUNT(*) FROM t.r', '1', 'refusals leave the rows');

CALL tap.finish();
