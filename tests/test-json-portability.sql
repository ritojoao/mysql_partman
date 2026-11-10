-- JSON portability: no CAST(... AS JSON) left in the routines (MariaDB has none); the dump still spells the
-- boolean options the same way, and a keyset batch (_batch_range) still reads its upper key back as JSON.
CALL tap.plan(9);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

DROP DATABASE IF EXISTS tjp;
CREATE DATABASE tjp;

-- dump: option columns are 1/0, pmax and list come out as JSON booleans
CREATE TABLE tjp.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('tjp.ev', 'created_at', '1 day', '{"premake": 2, "retention_keep_table": 1, "infinite_time_partitions": 0}');
CALL tap.lives_ok('CALL partman.dump_partitioned_table_definition(''tjp.ev'')', 'dump runs');
SET @cp = (SELECT statement FROM partman.partman_result WHERE kind = 'create_partition');
CALL tap.matches(@cp, '"retention_keep_table": 1', 'retention_keep_table: 1 as before');
CALL tap.matches(@cp, '"infinite_time_partitions": 0', 'infinite_time_partitions: 0 as before');

CREATE TABLE tjp.np (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('tjp.np', 'id', '4', '{"premake": 1, "pmax": false}');
CALL partman.dump_partitioned_table_definition('tjp.np');
SET @cp = (SELECT statement FROM partman.partman_result WHERE kind = 'create_partition');
CALL tap.matches(@cp, '"pmax": false', 'pmax: a JSON false, not a string');

CREATE TABLE tjp.li (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('tjp.li', 'id', '1', '{"premake": 1, "list": true}');
CALL partman.dump_partitioned_table_definition('tjp.li');
SET @cp = (SELECT statement FROM partman.partman_result WHERE kind = 'create_partition');
CALL tap.matches(@cp, '"list": true', 'list: a JSON true, not a string');

-- a batch through _batch_range
CREATE TABLE tjp.src (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO tjp.src (id, v)
  SELECT n, n * 10 FROM (SELECT 1 n UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8) i;
CREATE TABLE tjp.dst (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('tjp.dst', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''tjp.dst'', ''tjp.src'', ''{"batch_size": 3}'')', 'batches of 3');
CALL tap.partition_rows_is('tjp', 'dst', 'p0', 3, 'ids 1 to 3');
CALL tap.partition_rows_is('tjp', 'dst', 'p4', 4, 'ids 4 to 7');

-- no routine keeps the cast
CALL tap.is_empty('SELECT ROUTINE_NAME FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = ''partman'' AND ROUTINE_DEFINITION LIKE ''%AS JSON%''',
                  'no routine uses CAST AS JSON');

DROP DATABASE tjp;
CALL tap.finish();
