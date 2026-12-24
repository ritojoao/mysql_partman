-- check_default after undo_partition(table, keep config): the unpartitioned table is skipped, the others are reported.
CALL tap.plan(3);
SET @partman_quiet = 1;

CREATE TABLE t.b1 (id BIGINT NOT NULL PRIMARY KEY);
CALL partman.create_partition('t.b1', 'id', '10', '{"premake": 2}');
CREATE TABLE t.b2 (id BIGINT NOT NULL PRIMARY KEY);
CALL partman.create_partition('t.b2', 'id', '10', '{"premake": 2}');
INSERT INTO t.b2 VALUES (1000);
CALL partman.undo_partition('t.b1', 1);

CALL tap.lives_ok('CALL partman.check_default(0)', 'the existence probe does not raise');
CALL tap.query_is('SELECT GROUP_CONCAT(table_name) FROM partman.partman_result', 'b2', 'the other table is reported');
CALL partman.check_default(1);
CALL tap.query_is('SELECT CONCAT(table_name, '' '', row_count) FROM partman.partman_result', 'b2 1', 'exact count too');
CALL tap.finish();
