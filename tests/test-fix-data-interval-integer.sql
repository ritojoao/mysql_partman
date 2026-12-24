-- batch_interval follows the order of the source control column and, on an id table, puts its value unquoted into the
-- batch predicate: a source control column that is not an integer (id) or a date (time) is refused.
CALL tap.plan(7);
SET @partman_quiet = 1;

CREATE TABLE t.s (k BIGINT NOT NULL PRIMARY KEY, id VARCHAR(30) NOT NULL);
INSERT INTO t.s VALUES (1, '0 OR 1=1'), (2, '5');
CREATE TABLE t.d (k BIGINT NOT NULL, id BIGINT NOT NULL, PRIMARY KEY (k, id));
CALL partman.create_partition('t.d', 'id', '10', '{"premake": 1}');

CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', ''{"batch_interval": true}'')',
                   'needs an integer or date control column', 'a value that is not an integer is refused');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '0', 'nothing copied');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''d''', '0', 'no marker');
-- the MIN of these strings is '10': the row 5 would be left behind
TRUNCATE t.s;
INSERT INTO t.s VALUES (1, '10'), (2, '5'), (3, '25');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', ''{"batch_interval": true}'')',
                   'needs an integer or date control column', 'integers in a string column are refused too');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', NULL)', 'and copy by rows');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '3', 'all of them');
TRUNCATE t.d;
ALTER TABLE t.s MODIFY id BIGINT NOT NULL;
CALL partman.partition_data_proc('t.d', 't.s', '{"batch_interval": true}');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '3', 'an integer column copies by interval');

CALL tap.finish();
