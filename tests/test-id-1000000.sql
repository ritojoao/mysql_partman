-- id, interval 1000000, premake 2: premake follows MAX(id), empty table, jump of several intervals
CALL tap.plan(18);

CREATE TABLE t.items (id BIGINT NOT NULL, note VARCHAR(20), PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.create_parent(''t.items'', ''id'', ''id'', ''1000000'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'items', 'p0,p1000000,p2000000,pmax', 'initial layout');
CALL tap.partition_bound_is('t', 'items', 'p2000000', '3000000', 'last bound');

CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance on an empty table');
CALL tap.partitions_are('t', 'items', 'p0,p1000000,p2000000,pmax', 'empty table: layout unchanged');
CALL tap.log_count_is('t.items', 'premake', NULL, 0, 'empty table: nothing to premake');

INSERT INTO t.items (id) VALUES (1), (999999), (1000000), (2500000);
CALL tap.partition_rows_is('t', 'items', 'p0', 2, 'ids 1 and 999999 in p0');
CALL tap.partition_rows_is('t', 'items', 'p1000000', 1, 'id 1000000 starts the second partition');
CALL tap.partition_rows_is('t', 'items', 'p2000000', 1, 'id 2500000 in the third');

CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'items', 'p0,p1000000,p2000000,p3000000,p4000000,pmax', 'premake follows MAX(id) = 2500000');
CALL tap.partition_bound_is('t', 'items', 'p4000000', '5000000', 'bound of the last added');

-- jump: one id far beyond the layout lands in pmax, one run covers it
INSERT INTO t.items (id) VALUES (9500000);
CALL tap.partition_rows_is('t', 'items', 'pmax', 1, 'id 9500000 landed in pmax');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance after the jump');
CALL tap.log_count_is('t.items', 'check_pmax', 'alert', 1, 'pmax alert');
CALL tap.partitions_are('t', 'items',
  'p0,p1000000,p2000000,p3000000,p4000000,p5000000,p6000000,p7000000,p8000000,p9000000,p10000000,p11000000,pmax',
  'seven intervals added in one run');
CALL tap.partition_rows_is('t', 'items', 'p9000000', 1, 'row moved out of pmax');
CALL tap.partition_rows_is('t', 'items', 'pmax', 0, 'pmax empty');

SET @log_before = (SELECT COUNT(*) FROM partman.part_log);
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log', @log_before, 'idempotent: nothing logged');

CALL tap.finish();
