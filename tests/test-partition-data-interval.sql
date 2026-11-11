-- partition_data_proc option "batch_interval": with a source table, one batch is every source row whose control
-- value falls into ONE partition of the managed table, not batch_size rows. Intervals go up (order ASC) or down
-- (order DESC); an interval without rows is skipped and is no batch; the run resumes at the next interval; the
-- option is refused without a source table, with method stage, with batch_size and on a control column that is not
-- a date or time; a run resumes only in the mode it started in; without the option batches still move by rows
CALL tap.plan(64);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- source: 10 rows over 5 days, 10-22 has none
CREATE TABLE t.src (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src VALUES
  (1, '2026-10-20 03:00:00', 10), (2, '2026-10-20 12:30:00', 20), (3, '2026-10-20 23:59:59', 30),
  (4, '2026-10-21 00:00:00', 40), (5, '2026-10-21 18:00:00', 50),
  (6, '2026-10-23 01:00:00', 60), (7, '2026-10-23 09:00:00', 70), (8, '2026-10-23 10:00:00', 80), (9, '2026-10-23 22:00:00', 90),
  (10, '2026-10-24 05:00:00', 100);

-- ascending, one interval per call
CREATE TABLE t.dst (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-10-20"}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"batch_interval": true, "batches": 1}'')', 'asc: first call');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst', '3', 'asc: only the first day moved');
CALL tap.partition_rows_is('t', 'dst', 'p20261020', 3, 'asc: the three rows of 10-20, boundary 23:59:59 included');
CALL tap.query_is('SELECT JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.next'')) FROM partman.part_config WHERE table_name = ''dst''',
                  '2026-10-21 00:00:00', 'asc: the position is the start of the next interval');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''dst''', '1', 'asc: marker set after a stop by batches');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"batch_interval": true, "batches": 1}'')', 'asc: second call');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst', '5', 'asc: the second day moved');
CALL tap.partition_rows_is('t', 'dst', 'p20261021', 2, 'asc: the two rows of 10-21, midnight included');
CALL tap.partition_rows_is('t', 'dst', 'p20261022', 0, 'asc: the empty day stays empty');
CALL tap.query_is('SELECT JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.next'')) FROM partman.part_config WHERE table_name = ''dst''',
                  '2026-10-22 00:00:00', 'asc: the position is the end of the second day');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"batch_interval": true}'')', 'asc: the last call skips the empty day and finishes');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst', '10', 'asc: all rows copied');
CALL tap.partition_rows_is('t', 'dst', 'p20261023', 4, 'asc: the four rows of 10-23');
CALL tap.partition_rows_is('t', 'dst', 'p20261024', 1, 'asc: the row of 10-24');
CALL tap.partition_rows_is('t', 'dst', 'pmax', 0, 'asc: nothing in pmax');
CALL tap.query_is('SELECT SUM(v) FROM t.dst', '550', 'asc: values intact');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, ''/'', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''dst''',
                  '0/1', 'asc: marker and position cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND action = ''partition_data'' AND message LIKE ''batch %''',
                  '4', 'asc: four batches logged, the empty day is none');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND action = ''partition_data'' AND message = ''done: 10 rows''',
                  '1', 'asc: done logged');
CALL tap.query_is('SELECT COUNT(*) FROM t.src', '10', 'asc: the source keeps its rows');

-- descending
CREATE TABLE t.dst2 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst2', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-10-20"}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst2'', ''t.src'', ''{"batch_interval": true, "batches": 1, "order": "desc"}'')', 'desc: first call');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst2', '1', 'desc: only the newest day moved');
CALL tap.partition_rows_is('t', 'dst2', 'p20261024', 1, 'desc: the row of 10-24');
CALL tap.query_is('SELECT JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.next'')) FROM partman.part_config WHERE table_name = ''dst2''',
                  '2026-10-24 00:00:00', 'desc: the position is the start of the interval just moved');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst2'', ''t.src'', ''{"batch_interval": true, "batches": 1, "order": "DESC"}'')', 'desc: second call skips the empty day');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst2', '5', 'desc: the four rows of 10-23 moved');
CALL tap.partition_rows_is('t', 'dst2', 'p20261023', 4, 'desc: 10-23 in its partition');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst2'', ''t.src'', ''{"batch_interval": true, "order": "desc"}'')', 'desc: the last call finishes');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst2', '10', 'desc: all rows copied');
CALL tap.partition_rows_is('t', 'dst2', 'p20261020', 3, 'desc: the oldest day, the first partition');
CALL tap.partition_rows_is('t', 'dst2', 'p20261021', 2, 'desc: 10-21');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''dst2''', '0', 'desc: marker cleared');
CALL tap.query_is('SELECT SUM(v) FROM t.dst2', '550', 'desc: values intact');

-- id table, step 10: ids 20 to 29 have no rows
CREATE TABLE t.srci (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.srci VALUES (1, 1), (5, 5), (9, 9), (12, 12), (18, 18), (31, 31), (39, 39);
CREATE TABLE t.dst3 (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.dst3', 'id', '10', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst3'', ''t.srci'', ''{"batch_interval": true, "batches": 1}'')', 'id: first call');
CALL tap.partition_rows_is('t', 'dst3', 'p0', 3, 'id: ids 1 to 9');
CALL tap.query_is('SELECT JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.next'')) FROM partman.part_config WHERE table_name = ''dst3''',
                  '10', 'id: the position is the next id step');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst3'', ''t.srci'', ''{"batch_interval": true, "batches": 1}'')', 'id: second call');
CALL tap.partition_rows_is('t', 'dst3', 'p10', 2, 'id: ids 12 and 18');
CALL tap.query_is('SELECT JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.next'')) FROM partman.part_config WHERE table_name = ''dst3''',
                  '20', 'id: the position is 20');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst3'', ''t.srci'', ''{"batch_interval": true, "batches": 1}'')', 'id: third call jumps over the empty step and finishes');
CALL tap.partition_rows_is('t', 'dst3', 'p30', 2, 'id: ids 31 and 39');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst3', '7', 'id: all rows copied');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''dst3''', '0', 'id: marker cleared');
CALL tap.partition_rows_is('t', 'dst3', 'pmax', 0, 'id: nothing in pmax');

-- delete_source together with it
CREATE TABLE t.src4 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src4 SELECT id, created_at, v FROM t.src;
CREATE TABLE t.dst4 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst4', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-10-20"}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst4'', ''t.src4'', ''{"batch_interval": true, "batches": 1, "delete_source": true}'')', 'delete: first call');
CALL tap.query_is('SELECT COUNT(*) FROM t.src4', '7', 'delete: the moved day left the source');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst4', '3', 'delete: and is in the target');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst4'', ''t.src4'', ''{"batch_interval": true, "delete_source": true}'')', 'delete: second call finishes');
CALL tap.query_is('SELECT COUNT(*) FROM t.src4', '0', 'delete: source empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst4', '10', 'delete: all rows in the target');

-- refusals
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', NULL, ''{"batch_interval": true}'')', '^partman: option batch_interval needs a source table$', 'no source table');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', NULL, ''{"batch_interval": true, "method": "stage"}'')', '^partman: option batch_interval does not apply to method stage$', 'method stage');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"batch_interval": "yes"}'')', '^partman: option batch_interval must be true, false, 1 or 0$', 'invalid value');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"batch_interval": true, "batch_size": 5}'')', '^partman: option batch_size cannot be combined with option batch_interval', 'batch_size together with it');
CREATE TABLE t.srce (id BIGINT NOT NULL, ts BIGINT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.srce VALUES (1, UNIX_TIMESTAMP('2026-11-10 05:00:00'));
CREATE TABLE t.dste (id BIGINT NOT NULL, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CALL partman.create_partition('t.dste', 'ts', '1 day', '{"premake": 1, "epoch": "seconds"}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dste'', ''t.srce'', ''{"batch_interval": true}'')', '^partman: option batch_interval needs a control column of type date, datetime or timestamp', 'epoch column');
CALL tap.query_is('SELECT COUNT(*) FROM t.dste', '0', 'epoch: nothing copied');

-- a run resumes only in the mode it started in
CREATE TABLE t.dst5 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst5', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-10-20"}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst5'', ''t.src'', ''{"batch_interval": true, "batches": 1}'')', 'mode: start by intervals');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst5'', ''t.src'', ''{"batch_size": 4}'')', '^partman: an unfinished run copies one partition interval per batch; run it again with option batch_interval$', 'mode: resume by rows is refused');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''dst5''', '1', 'mode: the unfinished run is kept');
CREATE TABLE t.dst6 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst6', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-10-20"}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst6'', ''t.src'', ''{"batch_size": 4, "batches": 1}'')', 'mode: start by rows');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst6'', ''t.src'', ''{"batch_interval": true}'')', '^partman: an unfinished run copies batch_size rows per batch; run it again without option batch_interval$', 'mode: resume by intervals is refused');

-- option absent: batches move by rows as before (4 rows cross a day boundary: 3 + 1)
CREATE TABLE t.dst7 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst7', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-10-20"}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst7'', ''t.src'', ''{"batch_size": 4, "batches": 1}'')', 'default: one batch of 4 rows');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst7', '4', 'default: batch_size rows moved, not a day');
CALL tap.query_is('SELECT JSON_EXTRACT(partition_data_position, ''$.interval'') IS NULL FROM partman.part_config WHERE table_name = ''dst7''', '1', 'default: the position has no interval flag');

CALL tap.finish();
