-- partition_data_proc with a source table, time partitions: keyset batches by the source primary key, the
-- partitions each batch needs created first (nothing lands in pmax), delete_source, other layouts, refusals
CALL tap.plan(40);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- source: 30 rows, one per day from 2026-10-02
CREATE TABLE t.src (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src SELECT n, TIMESTAMP('2026-10-01 06:00:00') + INTERVAL n DAY, n * 10
  FROM (SELECT a.N + b.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
                                          (SELECT 0 N UNION SELECT 1 UNION SELECT 2) b) x WHERE n <= 30;
CREATE TABLE t.dst (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-10-01"}');
CALL tap.partition_count_is('t', 'dst', 43, 'empty table with partitions from 10-01 to 11-11 and pmax');

CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"batch_size": 7}'')', 'copy in batches of 7');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst', '30', 'all rows copied');
CALL tap.query_is('SELECT COUNT(*) FROM t.src', '30', 'the source keeps its rows by default');
CALL tap.partition_rows_is('t', 'dst', 'pmax', 0, 'nothing in pmax');
CALL tap.partition_rows_is('t', 'dst', 'p20261002', 1, 'row 1 in its day');
CALL tap.partition_rows_is('t', 'dst', 'p20261031', 1, 'row 30 in its day');
CALL tap.query_is('SELECT SUM(v) FROM t.dst', '4650', 'values intact');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, ''/'', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''dst''',
                  '0/1', 'marker and position cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND action = ''partition_data'' AND message LIKE ''batch %''',
                  '5', 'five batches logged (7+7+7+7+2)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND action = ''partition_data'' AND message LIKE ''done: 30 rows%''',
                  '1', 'done logged');

-- partitions ahead: a source reaching past the layout makes the partitions it needs, none in pmax
CREATE TABLE t.src2 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src2 VALUES (1, '2026-11-09 10:00:00', 1), (2, '2026-11-20 10:00:00', 2), (3, '2026-11-25 23:59:59', 3);
CREATE TABLE t.dst2 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst2', 'created_at', '1 day', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst2'', ''t.src2'', NULL)', 'rows past the layout, NULL options');
CALL tap.has_partition('t', 'dst2', 'p20261125', 'partition of the newest row created');
CALL tap.partition_rows_is('t', 'dst2', 'p20261125', 1, 'newest row in its partition');
CALL tap.partition_rows_is('t', 'dst2', 'pmax', 0, 'pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst2', '3', 'rows copied');

-- delete_source: the rows move
CREATE TABLE t.src3 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src3 SELECT id, created_at, v FROM t.src;
CREATE TABLE t.dst3 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst3', 'created_at', '1 day', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst3'', ''t.src3'', ''{"batch_size": 8, "delete_source": true}'')', 'delete_source');
CALL tap.query_is('SELECT COUNT(*) FROM t.src3', '0', 'source empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst3', '30', 'rows in the partitioned table');
CALL tap.partition_rows_is('t', 'dst3', 'pmax', 0, 'pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst3'' AND message LIKE ''started:%deleting from the source''', '1', 'start logged with delete');

-- an empty source finishes at once
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst3'', ''t.src3'', NULL)', 'empty source');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst3'' AND message = ''done: 0 rows''', '1', 'done with 0 rows');

-- RANGE(UNIX_TIMESTAMP) on TIMESTAMP, in UTC
SET @old_tz = @@SESSION.time_zone;
SET SESSION time_zone = '+00:00';
CREATE TABLE t.srct (id BIGINT NOT NULL, ts TIMESTAMP NOT NULL, PRIMARY KEY (id));
INSERT INTO t.srct VALUES (1, '2026-11-10 01:00:00'), (2, '2026-11-12 02:00:00'), (3, '2026-11-14 23:00:00');
CREATE TABLE t.dstt (id BIGINT NOT NULL, ts TIMESTAMP NOT NULL, PRIMARY KEY (id, ts));
CALL partman.create_partition('t.dstt', 'ts', '1 day', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dstt'', ''t.srct'', ''{"batch_size": 2}'')', 'TIMESTAMP column');
CALL tap.partition_rows_is('t', 'dstt', 'pmax', 0, 'TIMESTAMP: pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.dstt', '3', 'TIMESTAMP: rows copied');
SET SESSION time_zone = @old_tz;

-- integer epoch
CREATE TABLE t.srce (id BIGINT NOT NULL, ts BIGINT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.srce VALUES (1, UNIX_TIMESTAMP('2026-11-10 05:00:00')), (2, UNIX_TIMESTAMP('2026-11-13 05:00:00'));
CREATE TABLE t.dste (id BIGINT NOT NULL, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CALL partman.create_partition('t.dste', 'ts', '1 day', '{"premake": 1, "epoch": "seconds"}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dste'', ''t.srce'', NULL)', 'epoch column');
CALL tap.partition_rows_is('t', 'dste', 'pmax', 0, 'epoch: pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.dste', '2', 'epoch: rows copied');

-- refusals
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.nope'', ''t.src'', NULL)', '^partman: not managed', 'not managed');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"max_lag": 5}'')', '^partman: unknown option max_lag', 'max_lag is not an option');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"batch_size": 0}'')', '^partman: option batch_size must be an integer', 'batch_size 0');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', NULL, ''{"delete_source": true}'')', '^partman: option delete_source needs a source table', 'delete_source without a source');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''src'', NULL)', '^partman: source table must be schema-qualified', 'unqualified source');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''t.zzz'', NULL)', '^partman: source table not found', 'missing source');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''t.dst'', NULL)', '^partman: the source table is the managed table itself', 'source is the table');
CREATE TABLE t.nopk (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL);
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''t.nopk'', NULL)', '^partman: no primary key', 'source without primary key');
CREATE TABLE t.binpk (id BINARY(8) NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''t.binpk'', NULL)', '^partman: primary key column id has a type that cannot be paged', 'binary primary key');
CREATE TABLE t.badcol (id BIGINT NOT NULL, created_at DATETIME NOT NULL, w INT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''t.badcol'', NULL)', '^partman: column v of dst is missing in badcol', 'column mismatch');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''dst''', '0', 'refusals leave no marker');

CALL tap.finish();
