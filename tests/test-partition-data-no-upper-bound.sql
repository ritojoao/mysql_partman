-- partition_data_proc option "batch_interval": when no partition holds the next source value even after
-- _create_until ran, the run stops with an error instead of looping or misplacing rows. A LIST COLUMNS table
-- with a hole (p101 dropped) is such a case: _create_until only adds partitions above the highest id, so the
-- value 101 stays without a partition. Nothing is copied or deleted, in both orders.
CALL tap.plan(6);
SET @partman_quiet = 1;

CREATE TABLE t.lg (id BIGINT NOT NULL PRIMARY KEY, v INT NULL)
  PARTITION BY LIST COLUMNS (id) (PARTITION p100 VALUES IN (100), PARTITION p101 VALUES IN (101), PARTITION p102 VALUES IN (102));
CALL partman.create_partition('t.lg', 'id', '1', '{"premake": 2, "list": true}');
ALTER TABLE t.lg DROP PARTITION p101;

CREATE TABLE t.lg_src (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.lg_src VALUES (101, 1), (102, 2);

CALL tap.throws_ok('CALL partman.partition_data_proc(''t.lg'', ''t.lg_src'', ''{"batch_interval": true}'')', '^partman: no partition with an upper bound holds the value 101; stopped$', 'asc: the value in the hole is refused');
CALL tap.query_is('SELECT COUNT(*) FROM t.lg', '0', 'asc: nothing copied');
CALL tap.query_is('SELECT COUNT(*) FROM t.lg_src', '2', 'asc: the source keeps its rows');

CREATE TABLE t.lg2 (id BIGINT NOT NULL PRIMARY KEY, v INT NULL)
  PARTITION BY LIST COLUMNS (id) (PARTITION p100 VALUES IN (100), PARTITION p101 VALUES IN (101), PARTITION p102 VALUES IN (102));
CALL partman.create_partition('t.lg2', 'id', '1', '{"premake": 2, "list": true}');
ALTER TABLE t.lg2 DROP PARTITION p101;
CREATE TABLE t.lg2_src (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.lg2_src VALUES (101, 1);
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.lg2'', ''t.lg2_src'', ''{"batch_interval": true, "order": "desc"}'')', '^partman: no partition with an upper bound holds the value 101; stopped$', 'desc: the value in the hole is refused');
CALL tap.query_is('SELECT COUNT(*) FROM t.lg2', '0', 'desc: nothing copied');
CALL tap.query_is('SELECT COUNT(*) FROM t.lg2_src', '1', 'desc: the source keeps its row');

CALL tap.finish();
