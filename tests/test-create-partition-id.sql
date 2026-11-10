-- create_partition_id: create every partition up to the one that holds a value, by splitting pmax,
-- on the grid of the table (interval and offset_id), with the rules of maintenance.
CALL tap.plan(24);
SET @partman_quiet = 1;

-- interval 1000, offset 1: [NULL,1001) [1001,2001) [2001,3001) [3001,MAXVALUE)
CREATE TABLE t.o (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2, "offset_id": 1}');
CALL tap.partitions_are('t', 'o', 'p1,p1001,p2001,pmax', 'setup');

CALL tap.lives_ok('CALL partman.create_partition_id(''t.o'', 5200)', 'create up to a value');
CALL tap.partitions_are('t', 'o', 'p1,p1001,p2001,p3001,p4001,p5001,pmax', 'partitions through the one holding 5200');
CALL tap.partition_bound_is('t', 'o', 'p3001', '4001', 'first new bound');
CALL tap.partition_bound_is('t', 'o', 'p5001', '6001', 'last new bound');
CALL tap.log_count_is('t.o', 'create_partition', 'ok', 1, 'one statement logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''create_partition'' AND run_id IS NULL
                    AND statement = ''ALTER TABLE `t`.`o` REORGANIZE PARTITION pmax INTO (PARTITION `p3001` VALUES LESS THAN (4001), PARTITION `p4001` VALUES LESS THAN (5001), PARTITION `p5001` VALUES LESS THAN (6001), PARTITION pmax VALUES LESS THAN (MAXVALUE))''',
                  '1', 'a single REORGANIZE of pmax with the exact bounds');

CALL partman.create_partition_id('t.o', 2500);
CALL tap.partition_count_is('t', 'o', 7, 'value in an existing partition: nothing to do');
CALL tap.log_count_is('t.o', 'create_partition', NULL, 1, 'and nothing logged');

CALL partman.create_partition_id('t.o', 6001);
CALL tap.has_partition('t', 'o', 'p6001', 'a value on a bound belongs to the partition that starts there');
CALL tap.partition_count_is('t', 'o', 8, 'exactly one more');

-- rows waiting in pmax follow the split
INSERT INTO t.o (id) VALUES (8100), (8200);
CALL tap.partition_rows_is('t', 'o', 'pmax', 2, 'rows in pmax');
CALL partman.create_partition_id('t.o', 8200);
CALL tap.partition_rows_is('t', 'o', 'p8001', 2, 'rows moved to their partition');
CALL tap.partition_rows_is('t', 'o', 'pmax', 0, 'pmax empty');

-- pmax with more rows than pmax_repair_max_rows
UPDATE partman.part_config SET pmax_repair_max_rows = 1 WHERE table_name = 'o';
INSERT INTO t.o (id) VALUES (20000), (20001);
CALL tap.throws_ok('CALL partman.create_partition_id(''t.o'', 10500)',
                   '^partman: pmax holds more than pmax_repair_max_rows \\(1\\) rows', 'pmax too big to split');
CALL tap.partition_count_is('t', 'o', 10, 'nothing created');
DELETE FROM t.o WHERE id >= 20000;
UPDATE partman.part_config SET pmax_repair_max_rows = 100000 WHERE table_name = 'o';

-- max_partitions_per_run
UPDATE partman.part_config SET max_partitions_per_run = 2 WHERE table_name = 'o';
CALL tap.throws_ok('CALL partman.create_partition_id(''t.o'', 15000)',
                   '^partman: 6 partitions needed, more than max_partitions_per_run \\(2\\); nothing created', 'beyond max_partitions_per_run');
CALL tap.partition_count_is('t', 'o', 10, 'still nothing created');
CALL tap.lives_ok('CALL partman.create_partition_id(''t.o'', 10500)', 'within the limit');
CALL tap.has_partition('t', 'o', 'p10001', 'created');
UPDATE partman.part_config SET max_partitions_per_run = 100 WHERE table_name = 'o';

-- errors
CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2026-11-10 12:00:00');
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CALL tap.throws_ok('CALL partman.create_partition_id(''t.events'', 5)', '^partman: table is partitioned by time, use create_partition_time', 'time table refused');
CALL tap.throws_ok('CALL partman.create_partition_id(''t.nope'', 5)', '^partman: not managed: t.nope', 'unmanaged table refused');
CALL tap.throws_ok('CALL partman.create_partition_id(''t.o'', NULL)', '^partman: the value to create partitions up to is required', 'NULL value refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE maintenance_last_run IS NOT NULL', '0', 'maintenance_last_run untouched');

CALL tap.finish();
