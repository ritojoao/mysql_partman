-- batch_interval follows the order of the source control column and, on an id table, puts its value unquoted into the
-- batch predicate: a source control column that is not an integer (id) or a date (time) is refused.
CALL tap.plan(14);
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

-- DECIMAL(20,0) counts as an integer column and holds values that a BIGINT does not (before the fix
-- the copy never ended, hence "batches")
CREATE TABLE t.sc (k BIGINT NOT NULL PRIMARY KEY, id DECIMAL(20,0) NOT NULL);
INSERT INTO t.sc VALUES (1, 5), (2, 9223372036854775808);
TRUNCATE t.d;
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d'', ''t.sc'', ''{"batch_interval": true, "batches": 5}'')',
                   'past the signed BIGINT range', 'a value past BIGINT stops the copy');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '0', 'before anything is copied');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''d''', '0',
                  'and no unfinished run is left');
DELETE FROM t.sc WHERE k = 2;
INSERT INTO t.sc VALUES (3, 15);
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', ''t.sc'', ''{"batch_interval": true, "batches": 1}'')',
                  'without the value the copy starts');
-- the value arrives while the copy is unfinished
INSERT INTO t.sc VALUES (4, 9223372036854775808);
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d'', ''t.sc'', ''{"batch_interval": true, "batches": 5}'')',
                   'past the signed BIGINT range', 'a value that arrives during the copy stops it');
DELETE FROM t.sc WHERE k = 4;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', ''t.sc'', ''{"batch_interval": true}'')',
                  'with that row gone the copy goes on');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.d', '5,15', 'to the end');

CALL tap.finish();
