-- partition_data_proc with a source table, id partitions: composite primary keys paged across a repeated first
-- column, a string key, no-pmax and LIST COLUMNS layouts, uuid7, and the options on the id path
CALL tap.plan(25);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- composite primary key (id, seq): the first column repeats, so a batch boundary falls inside one id
CREATE TABLE t.src (id BIGINT NOT NULL, seq INT NOT NULL, v INT NULL, PRIMARY KEY (id, seq));
INSERT INTO t.src (id, seq, v)
  SELECT i.n, s.n, i.n * 100 + s.n
    FROM (SELECT 1 n UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8) i,
         (SELECT 1 n UNION SELECT 2 UNION SELECT 3) s;
CREATE TABLE t.dst (id BIGINT NOT NULL, seq INT NOT NULL, v INT NULL, PRIMARY KEY (id, seq));
CALL partman.create_partition('t.dst', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"batch_size": 5}'')', 'composite key, batches of 5');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst', '24', 'all 24 rows copied, none twice or lost');
CALL tap.query_is('SELECT SUM(v) FROM t.dst', (SELECT CAST(SUM(v) AS CHAR) FROM t.src), 'values intact');
CALL tap.partition_rows_is('t', 'dst', 'p0', 9, 'ids 1 to 3');
CALL tap.partition_rows_is('t', 'dst', 'p4', 12, 'ids 4 to 7');
CALL tap.partition_rows_is('t', 'dst', 'p8', 3, 'id 8: its partition was created ahead');
CALL tap.partition_rows_is('t', 'dst', 'pmax', 0, 'nothing in pmax');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND action = ''partition_data'' AND message LIKE ''batch %''',
                  '5', 'five batches (5+5+5+5+4)');

-- a string in the primary key and a quote inside it
CREATE TABLE t.srcs (id BIGINT NOT NULL, code VARCHAR(20) NOT NULL, PRIMARY KEY (id, code));
INSERT INTO t.srcs VALUES (1, 'a'), (1, 'it''s'), (1, 'z'), (2, 'a'), (2, 'b''c'), (3, 'x');
CREATE TABLE t.dsts (id BIGINT NOT NULL, code VARCHAR(20) NOT NULL, PRIMARY KEY (id, code));
CALL partman.create_partition('t.dsts', 'id', '10', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dsts'', ''t.srcs'', ''{"batch_size": 2}'')', 'string key with quotes');
CALL tap.query_is('SELECT COUNT(*) FROM t.dsts', '6', 'string key: rows copied');
CALL tap.query_is('SELECT COUNT(*) FROM t.dsts WHERE code LIKE ''%''''%''', '2', 'string key: quotes intact');

-- a table without pmax: the partitions come with ADD PARTITION
CREATE TABLE t.srcn (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.srcn VALUES (1, 1), (5, 5), (12, 12);
CREATE TABLE t.dstn (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.dstn', 'id', '4', '{"premake": 1, "pmax": false}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dstn'', ''t.srcn'', NULL)', 'no pmax');
CALL tap.query_is('SELECT COUNT(*) FROM t.dstn', '3', 'no pmax: rows copied');
CALL tap.has_partition('t', 'dstn', 'p12', 'no pmax: partition of the newest id');
CALL tap.hasnt_partition('t', 'dstn', 'pmax', 'still no pmax');

-- LIST COLUMNS: one partition per id
CREATE TABLE t.srcl (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.srcl VALUES (0, 0), (2, 2), (5, 5);
CREATE TABLE t.dstl (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.dstl', 'id', '1', '{"premake": 1, "list": true}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dstl'', ''t.srcl'', NULL)', 'LIST COLUMNS');
CALL tap.query_is('SELECT COUNT(*) FROM t.dstl', '3', 'LIST: rows copied');
CALL tap.has_partition('t', 'dstl', 'p5', 'LIST: partition of the newest id');

-- uuid7
SET SESSION time_zone = '+00:00';
CREATE TABLE t.srcu (id BINARY(16) NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.srcu VALUES
  (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-10 12:00:00') * 1000), 12, '0'), '70008000000000000001')), 1),
  (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-13 08:00:00') * 1000), 12, '0'), '70008000000000000002')), 2);
CREATE TABLE t.dstu (id BINARY(16) NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.dstu', 'id', '1 day', '{"premake": 1, "uuid": "v7"}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dstu'', ''t.srcu'', NULL)', '^partman: primary key column id has a type that cannot be paged',
                   'uuid7 source with a BINARY(16) key: clean refusal');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''dstu''', '0', 'uuid7: no marker left');
CALL tap.partition_rows_is('t', 'dstu', 'pmax', 0, 'uuid7: target untouched');
-- ...but a uuid7 table can take rows from a source with an integer key
CREATE TABLE t.srcu2 (n BIGINT NOT NULL, id BINARY(16) NOT NULL, v INT NULL, PRIMARY KEY (n));
INSERT INTO t.srcu2 SELECT 1, id, v FROM t.srcu WHERE v = 1;
INSERT INTO t.srcu2 SELECT 2, id, v FROM t.srcu WHERE v = 2;
CREATE TABLE t.dstu2 (n BIGINT NOT NULL, id BINARY(16) NOT NULL, v INT NULL, PRIMARY KEY (n, id));
CALL partman.create_partition('t.dstu2', 'id', '1 day', '{"premake": 1, "uuid": "v7"}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dstu2'', ''t.srcu2'', ''{"batch_size": 1}'')', 'uuid7 target, integer source key');
CALL tap.partition_rows_is('t', 'dstu2', 'pmax', 0, 'uuid7 target: pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.dstu2', '2', 'uuid7 target: rows copied');
CALL tap.has_partition('t', 'dstu2', 'p20261113', 'uuid7 target: partition of the newest row');

CALL tap.finish();
