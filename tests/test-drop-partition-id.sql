-- drop_partition_id: apply retention once to an id table (partitions entirely below MAX(id) - retention),
-- with the given values or the configured ones (NULL), without changing part_config.
CALL tap.plan(27);
SET @partman_quiet = 1;

-- interval 1000, offset 1: p1 [NULL,1001) p1001 p2001 p3001 p4001 p5001 pmax
CREATE TABLE t.o (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2, "offset_id": 1}');
CALL partman.create_partition_id('t.o', 5200);
INSERT INTO t.o (id) VALUES (500), (1500), (2500), (3500), (4500), (5200);
CALL tap.partitions_are('t', 'o', 'p1,p1001,p2001,p3001,p4001,p5001,pmax', 'setup');

CALL tap.throws_ok('CALL partman.drop_partition_id(''t.o'', NULL, NULL, NULL, 0)', '^partman: no retention', 'no retention anywhere');

-- cut = MAX(id) - retention = 5200 - 2000 = 3200: partitions whose bound is <= 3200 expire (p1, p1001, p2001)
CALL tap.lives_ok('CALL partman.drop_partition_id(''t.o'', ''2000'', 0, NULL, 1)', 'dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'one statement planned');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `t`.`o` DROP PARTITION `p1`, `p1001`, `p2001`', 'the partitions that expired');
CALL tap.partition_count_is('t', 'o', 7, 'dry run changed nothing');
CALL tap.log_count_is('t.o', 'retention', 'dry_run', 1, 'dry run logged');

CALL tap.lives_ok('CALL partman.drop_partition_id(''t.o'', ''2000'', 0, NULL, 0)', 'drop with explicit values');
CALL tap.partitions_are('t', 'o', 'p3001,p4001,p5001,pmax', 'expired partitions dropped');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.o', '3500,4500,5200', 'rows below the cut went with them');
CALL tap.query_is('SELECT CONCAT(COALESCE(retention, ''-''), '' '', retention_keep_table, '' '', COALESCE(retention_schema, ''-''), '' '', COALESCE(maintenance_last_run, ''-''))
                     FROM partman.part_config WHERE table_name = ''o''', '- 1 - -', 'part_config unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''ok'' AND run_id IS NULL
                     AND statement = ''ALTER TABLE `t`.`o` DROP PARTITION `p1`, `p1001`, `p2001`''', '1', 'logged as retention, outside a maintenance run');

CALL tap.lives_ok('CALL partman.drop_partition_id(''t.o'', ''2000'', 0, NULL, 0)', 'run again');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'nothing to do');

-- keep the data
CALL partman.drop_partition_id('t.o', '1000', 1, 't_archive', 0);
CALL tap.has_table('t_archive', 'o_p3001', 'archive table in the schema given');
CALL tap.query_is('SELECT GROUP_CONCAT(id) FROM t_archive.o_p3001', '3500', 'with the rows of the partition');
CALL tap.partitions_are('t', 'o', 'p4001,p5001,pmax', 'partition gone from the table');

-- NULL = configured values
UPDATE partman.part_config SET retention = '100', retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'o';
CALL partman.drop_partition_id('t.o', NULL, NULL, NULL, 0);
CALL tap.has_table('t_archive', 'o_p4001', 'configured retention, keep_table and schema');
CALL tap.partitions_are('t', 'o', 'p5001,pmax', 'archived');

-- an empty table has no maximum: nothing expires
CREATE TABLE t.e (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.e', 'id', '10', '{"premake": 3}');
CALL tap.lives_ok('CALL partman.drop_partition_id(''t.e'', ''5'', 0, NULL, 0)', 'empty table');
CALL tap.partition_count_is('t', 'e', 5, 'nothing dropped');

-- the last partition before pmax stays, however far the data is
INSERT INTO t.e (id) VALUES (1000000);
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.e'', ''5'', 0, NULL, 0)', '^partman: retention failed: MAX', 'MAX too far ahead is refused, as maintenance does');
UPDATE partman.part_config SET max_partitions_per_run = 1000000 WHERE table_name = 'e';
CALL partman.drop_partition_id('t.e', '5', 0, NULL, 0);
CALL tap.partitions_are('t', 'e', 'p30,pmax', 'the newest partition is kept');

-- errors
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.o'', ''abc'', 0, NULL, 0)', '^partman: invalid id interval: abc', 'bad retention');
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.o'', ''1000'', 1, ''nope'', 0)', '^partman: schema does not exist: nope', 'archive schema must exist');
CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2026-11-10 12:00:00');
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.events'', ''1000'', 0, NULL, 0)', '^partman: table is partitioned by time, use drop_partition_time', 'time table refused');
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.nope'', ''1000'', 0, NULL, 0)', '^partman: not managed: t.nope', 'unmanaged table refused');

CALL tap.finish();
