-- undo_partition_proc interrupted after REMOVE PARTITIONING (the flag is set, the table is no longer partitioned):
-- the next call moves what is left and finishes. The state is set by hand.
CALL tap.plan(17);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- empty table, NULL target
CREATE TABLE t.r (id BIGINT NOT NULL PRIMARY KEY);
CALL partman.create_partition('t.r', 'id', '10', '{"premake": 1}');
UPDATE partman.part_config SET undo_in_progress = 1 WHERE table_name = 'r';
ALTER TABLE t.r REMOVE PARTITIONING;
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.r'', NULL, ''{"keep_partitions": true}'')', '^partman: table is not partitioned', 'keep_partitions cannot be honoured any more');
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.r'', NULL, NULL)', 'empty table: the run finishes');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''r''', '0', 'part_config row deleted');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''r'' AND action = ''undo'' AND message LIKE ''done: 0 rows moved%''', '1', 'done logged');

-- rows left in the unpartitioned table
CREATE TABLE t.s (id BIGINT NOT NULL PRIMARY KEY);
CALL partman.create_partition('t.s', 'id', '10', '{"premake": 1}');
INSERT INTO t.s VALUES (1), (2), (3);
CREATE TABLE t.s_plain (id BIGINT NOT NULL PRIMARY KEY);
UPDATE partman.part_config SET undo_in_progress = 1 WHERE table_name = 's';
ALTER TABLE t.s REMOVE PARTITIONING;
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.s'', NULL, NULL)', '^partman: target table required', 'rows left and no target');
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.s'', ''t.s_plain'', ''{"dry_run": true}'')', 'dry run of the resume');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE statement LIKE ''%PARTITION%''', '0', 'the plan names no partition');
CALL tap.query_is('SELECT COUNT(*) FROM t.s', '3', 'dry run moved nothing');
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.s'', ''t.s_plain'', ''{"batch_size": 2, "batches": 1}'')', 'resume, one batch');
CALL tap.query_is('SELECT COUNT(*) FROM t.s_plain', '2', 'one batch moved');
CALL tap.query_is('SELECT undo_in_progress FROM partman.part_config WHERE table_name = ''s''', '1', 'still unfinished');
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.s'', ''t.s_plain'', ''{"batch_size": 2}'')', 'resume to the end');
CALL tap.query_is('SELECT COUNT(*) FROM t.s_plain', '3', 'all rows in the target');
CALL tap.query_is('SELECT COUNT(*) FROM t.s', '0', 'the table is empty');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''s''', '0', 'config row deleted');

-- no unfinished undo: the old refusal stays
CREATE TABLE t.n (id BIGINT NOT NULL PRIMARY KEY);
CALL partman.create_partition('t.n', 'id', '10', '{"premake": 1}');
ALTER TABLE t.n REMOVE PARTITIONING;
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.n'', NULL, NULL)', '^partman: table is not partitioned', 'undo_in_progress 0: refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''n''', '1', 'config row kept');

CALL tap.finish();
