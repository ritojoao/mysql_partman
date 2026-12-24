-- A row deleted from the old table after it was copied must not come back with convert_cutover. pre_verify compares
-- below the highest copied key only, and the check after the swap up to the highest key of the old table, so the
-- highest copied rows were in neither.
-- Plan: 16 assertions.
CALL tap.plan(16);
SET @partman_quiet = 1;

-- an AUTO_INCREMENT key: the highest copied row is deleted
CREATE TABLE t.d (id BIGINT NOT NULL AUTO_INCREMENT, v VARCHAR(10), PRIMARY KEY (id));
INSERT INTO t.d VALUES (1, 'a'), (2, 'b'), (3, 'c');
CREATE TABLE t.d_new LIKE t.d;
CALL partman.create_partition('t.d_new', 'id', '10', '{"premake": 2}');
CALL partman.partition_data_proc('t.d_new', 't.d', NULL);
DELETE FROM t.d WHERE id = 3;
INSERT INTO t.d (v) VALUES ('d');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.d'', ''t.d_new'', NULL)', 'nothing changed: 1 rows of the new table',
                   'the cutover stops before the swap');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.d', '1,2,4', 'the old table keeps its name');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.d_new', '1,2,3', 'the new table is as it was');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND message LIKE ''1 rows copied%first keys: 3''',
                  '1', 'part_log names the key');
DELETE FROM t.d_new WHERE id = 3;
CALL tap.lives_ok('CALL partman.convert_cutover(''t.d'', ''t.d_new'', NULL)', 'with the row deleted there too, the cutover runs');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.d', '1,2,4', 'and the live table has the right rows');

-- a composite key with equal first values, pre_verify off: reported after the swap, nothing deleted
CREATE TABLE t.c (ts BIGINT NOT NULL, id BIGINT NOT NULL, PRIMARY KEY (ts, id));
INSERT INTO t.c VALUES (1, 1), (5, 2), (5, 3), (5, 4);
CREATE TABLE t.c_new LIKE t.c;
CALL partman.create_partition('t.c_new', 'ts', '10', '{"premake": 2}');
CALL partman.partition_data_proc('t.c_new', 't.c', NULL);
DELETE FROM t.c WHERE id IN (2, 3);
CALL tap.throws_ok('CALL partman.convert_cutover(''t.c'', ''t.c_new'', NULL)', 'nothing changed: 2 rows of the new table',
                   'two rows of a composite key stop it');
DELETE FROM t.c WHERE ts = 5;
CALL tap.throws_ok('CALL partman.convert_cutover(''t.c'', ''t.c_new'', ''{"pre_verify": false}'')',
                   'names are swapped, but 3 rows', 'without pre_verify the swap is made and reported');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.c', '1,2,3,4', 'nothing is deleted');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.c_old', '1', 'the old table is parked');
CALL tap.query_is('SELECT table_name FROM partman.part_config WHERE table_name IN (''c'', ''c_new'')', 'c', 'part_config follows');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND message LIKE ''3 rows copied%first keys: 5/2, 5/3, 5/4''',
                  '1', 'part_log names the keys');

-- a binary key column, logged in hexadecimal
CREATE TABLE t.b (id BIGINT NOT NULL, k VARBINARY(8) NOT NULL, PRIMARY KEY (id, k));
INSERT INTO t.b VALUES (1, x'10'), (2, x'00ff');
CREATE TABLE t.b_new LIKE t.b;
CALL partman.create_partition('t.b_new', 'id', '10', '{"premake": 2}');
INSERT INTO t.b_new SELECT * FROM t.b;
DELETE FROM t.b WHERE id = 2;
CALL tap.throws_ok('CALL partman.convert_cutover(''t.b'', ''t.b_new'', NULL)', 'nothing changed: 1 rows', 'a binary key');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message LIKE ''1 rows copied%first keys: 2/00FF''', '1', 'in hexadecimal');
-- the new table was emptied, so nothing is left over and the tail copies everything
DELETE FROM t.b_new;
CALL tap.lives_ok('CALL partman.convert_cutover(''t.b'', ''t.b_new'', NULL)', 'an empty new table is filled by the tail');
CALL tap.query_is('SELECT COUNT(*) FROM t.b', '1', 'with the one row of the old one');
CALL tap.finish();
