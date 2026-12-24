-- batch_interval on an id table puts the source value unquoted into the batch predicate: a source control column
-- that holds anything but integers is refused before that, whatever sql_mode the routines were installed with.
CALL tap.plan(5);
SET @partman_quiet = 1;

CREATE TABLE t.s (k BIGINT NOT NULL PRIMARY KEY, id VARCHAR(30) NOT NULL);
INSERT INTO t.s VALUES (1, '0 OR 1=1'), (2, '5');
CREATE TABLE t.d (k BIGINT NOT NULL, id BIGINT NOT NULL, PRIMARY KEY (k, id));
CALL partman.create_partition('t.d', 'id', '10', '{"premake": 1}');

CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', ''{"batch_interval": true}'')',
                   'integer control values', 'a value that is not an integer is refused');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '0', 'nothing copied');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''d''', '0', 'no marker');
UPDATE t.s SET id = '-3' WHERE k = 1;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', ''{"batch_interval": true}'')', 'integers in a string column still copy');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '2', 'both rows copied');

CALL tap.finish();
