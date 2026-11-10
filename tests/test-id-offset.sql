-- id partitioning: offset_id, start_partition and maintenance on the same grid
CALL tap.plan(19);

-- interval 1000, offset 1: partitions are [1,1001), [1001,2001), ...
CREATE TABLE t.o (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2, "offset_id": 1}');
CALL tap.partitions_are('t', 'o', 'p1,p1001,p2001,pmax', 'grid starts at the offset');
CALL tap.partition_bound_is('t', 'o', 'p1', '1001', 'first bound');
CALL tap.partition_bound_is('t', 'o', 'p2001', '3001', 'last bound');
CALL tap.query_is('SELECT offset_id FROM partman.part_config WHERE table_name = ''o''', '1', 'offset stored');
INSERT INTO t.o (id) VALUES (0), (1), (1000), (1001), (2000), (2001), (2500);
CALL tap.partition_rows_is('t', 'o', 'p1', 3, '0, 1 and 1000 in the first partition');
CALL tap.partition_rows_is('t', 'o', 'p1001', 2, '1001 and 2000');
CALL tap.partition_rows_is('t', 'o', 'p2001', 2, '2001 and 2500');

INSERT INTO t.o (id) VALUES (4200);
CALL partman.run_maintenance_table('t.o', NULL, FALSE);
CALL tap.partitions_are('t', 'o', 'p1,p1001,p2001,p3001,p4001,p5001,p6001,pmax', 'maintenance keeps the offset grid and premakes 2 past the max');
CALL tap.partition_rows_is('t', 'o', 'p4001', 1, '4200 moved out of pmax');
CALL tap.partition_rows_is('t', 'o', 'pmax', 0, 'pmax empty');

-- retention on the same grid: cut is max - 2000 = 2200
UPDATE partman.part_config SET retention = '2000', retention_keep_table = 0 WHERE table_name = 'o';
CALL partman.run_maintenance_table('t.o', NULL, FALSE);
CALL tap.partitions_are('t', 'o', 'p2001,p3001,p4001,p5001,p6001,pmax', 'partitions up to 2001 are dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.o', '3', 'only 2001, 2500 and 4200 remain');

-- offset 5, interval 10
CREATE TABLE t.o5 (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o5', 'id', '10', '{"premake": 1, "offset_id": 5}');
CALL tap.partitions_are('t', 'o5', 'p5,p15,pmax', 'offset 5, interval 10');
INSERT INTO t.o5 (id) VALUES (33);
CALL partman.run_maintenance_table('t.o5', NULL, FALSE);
CALL tap.partitions_are('t', 'o5', 'p5,p15,p25,p35,pmax', 'max 33 adds p25 and p35');

-- start_partition aligned down to the offset grid
CREATE TABLE t.os (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.os', 'id', '1000', '{"premake": 1, "offset_id": 1, "start_partition": 2500}');
CALL tap.partitions_are('t', 'os', 'p2001,p3001,pmax', '2500 is in [2001, 3001)');

-- negative start
CREATE TABLE t.neg (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.neg', 'id', '1000', '{"premake": 1, "start_partition": -2500}');
CALL tap.partitions_are('t', 'neg', 'p-3000,p-2000,p-1000,p0,p1000,pmax', 'negative start aligned down');
INSERT INTO t.neg (id) VALUES (-5);
CALL tap.partition_rows_is('t', 'neg', 'p-1000', 1, '-5 in [-1000, 0)');

-- rejections
CREATE TABLE t.r (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_partition(''t.r'', ''id'', ''1000'', ''{"offset_id": 1000}'')', '^partman: option offset_id', 'offset equal to the interval');
CREATE TABLE t.rt (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.throws_ok('CALL partman.create_partition(''t.rt'', ''created_at'', ''1 day'', ''{"offset_id": 1}'')', '^partman: option offset_id is only for id partitioning', 'offset on a time table');

CALL tap.finish();
