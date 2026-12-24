-- A row deleted from the old table after it was copied must not come back with convert_cutover. pre_verify compares
-- below the highest copied key only, and the check after the swap up to the highest key of the old table, so the
-- highest copied rows were in neither.
-- Plan: 25 assertions.
CALL tap.plan(25);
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
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND message LIKE ''1 rows of %first keys: 3''',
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
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND message LIKE ''3 rows of %first keys: 5/2, 5/3, 5/4''',
                  '1', 'part_log names the keys');

-- a binary key column, logged in hexadecimal
CREATE TABLE t.b (id BIGINT NOT NULL, k VARBINARY(8) NOT NULL, PRIMARY KEY (id, k));
INSERT INTO t.b VALUES (1, x'10'), (2, x'00ff');
CREATE TABLE t.b_new LIKE t.b;
CALL partman.create_partition('t.b_new', 'id', '10', '{"premake": 2}');
INSERT INTO t.b_new SELECT * FROM t.b;
DELETE FROM t.b WHERE id = 2;
CALL tap.throws_ok('CALL partman.convert_cutover(''t.b'', ''t.b_new'', NULL)', 'nothing changed: 1 rows', 'a binary key');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message LIKE ''1 rows of %first keys: 2/00FF''', '1', 'in hexadecimal');
-- the new table was emptied, so nothing is left over and the tail copies everything
DELETE FROM t.b_new;
CALL tap.lives_ok('CALL partman.convert_cutover(''t.b'', ''t.b_new'', NULL)', 'an empty new table is filled by the tail');
CALL tap.query_is('SELECT COUNT(*) FROM t.b', '1', 'with the one row of the old one');

-- every deleted row is listed, not only those from the highest copied key up
CREATE TABLE t.a (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, v INT);
INSERT INTO t.a (v) VALUES (1), (2), (3), (4), (5);
CREATE TABLE t.a_new LIKE t.a;
CALL partman.create_partition('t.a_new', 'id', '10', '{"premake": 2}');
CALL partman.partition_data_proc('t.a_new', 't.a', NULL);
DELETE FROM t.a WHERE id IN (2, 4, 5);
CALL tap.throws_ok('CALL partman.convert_cutover(''t.a'', ''t.a_new'', ''{"pre_verify": false}'')',
                   'names are swapped, but 3 rows', 'rows below the highest key count too');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND message LIKE ''3 rows of a are not in a_old%first keys: 2, 4, 5''',
                  '1', 'part_log names all of them');

-- a BIT key column is logged in hexadecimal
CREATE TABLE t.bt (id BIGINT NOT NULL, f BIT(8) NOT NULL, PRIMARY KEY (id, f));
INSERT INTO t.bt VALUES (1, b'11111111'), (2, b'10000001');
CREATE TABLE t.bt_new LIKE t.bt;
CALL partman.create_partition('t.bt_new', 'id', '10', '{"premake": 2}');
INSERT INTO t.bt_new SELECT * FROM t.bt;
DELETE FROM t.bt WHERE id = 2;
CALL tap.throws_ok('CALL partman.convert_cutover(''t.bt'', ''t.bt_new'', NULL)', 'nothing changed: 1 rows', 'a BIT key');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message LIKE ''1 rows of bt_new are not in bt:%first keys: 2/81''', '1',
                  'in hexadecimal too');

-- a tail that fails after the swap (here: a check of the new table) leaves part_config on the live table
CREATE TABLE t.f (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, v INT);
INSERT INTO t.f (v) VALUES (1), (2);
CREATE TABLE t.f_new LIKE t.f;
CALL partman.create_partition('t.f_new', 'id', '10', '{"premake": 2}');
CALL partman.partition_data_proc('t.f_new', 't.f', NULL);
ALTER TABLE t.f_new ADD CONSTRAINT f_small CHECK (v < 100);
INSERT INTO t.f (v) VALUES (500);
CALL tap.throws_ok('CALL partman.convert_cutover(''t.f'', ''t.f_new'', NULL)', 'f_small', 'the tail fails');
CALL tap.query_is('SELECT table_name FROM partman.part_config WHERE table_name IN (''f'', ''f_new'')', 'f',
                  'part_config names the live table');
CALL tap.lives_ok('CALL partman.convert_cutover(''t.f'', ''t.f_new'', ''{"rollback": true}'')', 'and the rollback runs');
CALL tap.query_is('SELECT table_name FROM partman.part_config WHERE table_name IN (''f'', ''f_new'')', 'f_new',
                  'and names it back');

-- a key that is gone from both tables (deleted by a trigger, or by an application that writes to both) is no finding
CREATE TABLE t.g (id BIGINT NOT NULL PRIMARY KEY);
CREATE TABLE t.g_new LIKE t.g;
INSERT INTO t.g VALUES (1);
INSERT INTO t.g_new VALUES (1), (2);
CREATE TEMPORARY TABLE partman.partman_tail_keys (id BIGINT NOT NULL PRIMARY KEY);
INSERT INTO partman.partman_tail_keys VALUES (1), (2), (3);
CALL partman._convert_gone(1, 't', 'g', 'g_new', 'k.id = o.id', 'n.id = o.id', NULL, @gone);
CALL tap.query_is('SELECT @gone', '1', 'a key gone from both tables is not counted');
CALL tap.finish();
