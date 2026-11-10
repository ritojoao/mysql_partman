-- undo_partition and undo_partition_proc on id partitions, a composite primary key, no pmax, LIST COLUMNS, uuid7
-- and the refusals that belong to those layouts
CALL tap.plan(23);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- id partitions, composite primary key paged inside each partition
CREATE TABLE t.a (id BIGINT NOT NULL, seq INT NOT NULL, v INT NULL, PRIMARY KEY (id, seq));
CALL partman.create_partition('t.a', 'id', '10', '{"premake": 2}');
INSERT INTO t.a SELECT i.n, s.n, i.n * 10 + s.n
  FROM (SELECT 1 n UNION SELECT 5 UNION SELECT 12 UNION SELECT 18 UNION SELECT 25 UNION SELECT 33 UNION SELECT 47) i,
       (SELECT 1 n UNION SELECT 2 UNION SELECT 3) s;
CREATE TABLE t.a_plain (id BIGINT NOT NULL, seq INT NOT NULL, v INT NULL, PRIMARY KEY (id, seq));
CALL tap.query_is('SELECT COUNT(*) FROM t.a', '21', '21 rows, some in pmax');
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.a'', ''t.a_plain'', ''{"batch_size": 4}'')', 'id partitions, batches of 4');
CALL tap.query_is('SELECT COUNT(*) FROM t.a_plain', '21', 'all rows moved');
CALL tap.query_is('SELECT SUM(v) FROM t.a_plain', (SELECT CAST(SUM(i.n * 10 + s.n) AS CHAR)
                    FROM (SELECT 1 n UNION SELECT 5 UNION SELECT 12 UNION SELECT 18 UNION SELECT 25 UNION SELECT 33 UNION SELECT 47) i,
                         (SELECT 1 n UNION SELECT 2 UNION SELECT 3) s), 'values intact');
CALL tap.query_is('SELECT COUNT(*) FROM t.a', '0', 'source empty');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''a'' AND PARTITION_NAME IS NOT NULL', '0', 'partitioning removed');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''a''', '0', 'config row deleted');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''a'' AND action = ''undo'' AND message LIKE ''batch %''', '7', 'seven batches: partitions of 6, 6 and 3 rows and pmax with 6, in batches of 4 that never span two partitions');

-- no pmax
CREATE TABLE t.n (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n', 'id', '10', '{"premake": 2, "pmax": false}');
INSERT INTO t.n VALUES (1, 1), (11, 11), (25, 25);
CREATE TABLE t.n_plain (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.n'', ''t.n_plain'', NULL)', 'no pmax');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_plain', '3', 'no pmax: rows moved');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''n'' AND PARTITION_NAME IS NOT NULL', '0', 'no pmax: partitioning removed');

-- LIST COLUMNS
CREATE TABLE t.l (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.l', 'id', '1', '{"premake": 3, "list": true}');
INSERT INTO t.l VALUES (0, 0), (2, 2), (3, 3);
CREATE TABLE t.l_plain (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.l'', ''t.l_plain'', ''{"batch_size": 1}'')', 'LIST COLUMNS');
CALL tap.query_is('SELECT COUNT(*) FROM t.l_plain', '3', 'LIST: rows moved');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''l''', '0', 'LIST: config row deleted');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''l'' AND PARTITION_NAME IS NOT NULL', '0', 'LIST: partitioning removed');

-- undo_partition on a LIST COLUMNS table
CREATE TABLE t.l2 (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.l2', 'id', '1', '{"premake": 2, "list": true}');
INSERT INTO t.l2 VALUES (1, 1);
CALL tap.lives_ok('CALL partman.undo_partition(''t.l2'', 0)', 'undo_partition on LIST COLUMNS');
CALL tap.query_is('SELECT COUNT(*) FROM t.l2', '1', 'LIST: row kept');

-- uuid7: composite key (n, id) pages; a table whose key is the BINARY(16) alone is refused
SET SESSION time_zone = '+00:00';
CREATE TABLE t.u (n BIGINT NOT NULL, id BINARY(16) NOT NULL, PRIMARY KEY (n, id));
CALL partman.create_partition('t.u', 'id', '1 day', '{"premake": 1, "uuid": "v7"}');
INSERT INTO t.u VALUES (1, UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-10 12:00:00') * 1000), 12, '0'), '70008000000000000001'))),
                       (2, UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-11 12:00:00') * 1000), 12, '0'), '70008000000000000002')));
CREATE TABLE t.u_plain (n BIGINT NOT NULL, id BINARY(16) NOT NULL, PRIMARY KEY (n));
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u'', ''t.u_plain'', NULL)', '^partman: primary key column id has a type that cannot be paged',
                   'uuid7: a BINARY key column is refused (the first column pages, the second is binary)');
CALL tap.query_is('SELECT CONCAT(undo_in_progress, (SELECT COUNT(*) FROM t.u), (SELECT COUNT(*) FROM t.u_plain)) FROM partman.part_config WHERE table_name = ''u''', '020', 'uuid7: nothing moved, no marker');
CALL tap.lives_ok('CALL partman.undo_partition(''t.u'', 0)', 'uuid7: undo_partition needs no paging');
CALL tap.query_is('SELECT COUNT(*) FROM t.u', '2', 'uuid7: rows kept');

-- the keep_partitions + resume path when the run stops in the middle of a partition
CREATE TABLE t.k (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.k', 'id', '100', '{"premake": 1}');
INSERT INTO t.k SELECT n, n FROM (SELECT a.N + b.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a, (SELECT 0 N UNION SELECT 1 UNION SELECT 2) b) x;
CREATE TABLE t.k_plain (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.undo_partition_proc('t.k', 't.k_plain', '{"batch_size": 7, "batches": 2, "keep_partitions": true}');
CALL tap.query_is('SELECT CONCAT((SELECT COUNT(*) FROM t.k_plain), ''/'', (SELECT COUNT(*) FROM t.k), ''/'', undo_in_progress) FROM partman.part_config WHERE table_name = ''k''', '14/16/1', 'stopped inside a partition');
CALL partman.undo_partition_proc('t.k', 't.k_plain', '{"batch_size": 7, "keep_partitions": true}');
CALL tap.query_is('SELECT COUNT(*) FROM t.k_plain', '30', 'resumed: every row once');

CALL tap.finish();
