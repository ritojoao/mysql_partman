-- id retention: expired means upper bound <= MAX(id) - retention; the clock plays no part
CALL tap.plan(13);
CALL tap.set_recursion_depth(10000);

CREATE TABLE t.items (id BIGINT NOT NULL, note VARCHAR(20), PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.create_parent(''t.items'', ''id'', ''id'', ''1000'', 2)', 'create_parent');

INSERT INTO t.items (id) WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 2500) SELECT n FROM s;
CALL partman.run_maintenance_table('t.items', NULL, FALSE);
CALL tap.partitions_are('t', 'items', 'p0,p1000,p2000,p3000,p4000,pmax', 'premake from MAX(id) = 2500');

-- MAX = 4500, retention 2000: cut 2500, p0 and p1000 expired, p2000 (bound 3000) not
INSERT INTO t.items (id) WITH RECURSIVE s (n) AS (SELECT 2501 UNION ALL SELECT n + 1 FROM s WHERE n < 4500) SELECT n FROM s;
UPDATE partman.part_config SET retention = '2000', retention_keep_table = 0 WHERE table_name = 'items';
CALL partman.run_maintenance_table('t.items', NULL, FALSE);
CALL tap.partitions_are('t', 'items', 'p2000,p3000,p4000,p5000,p6000,pmax', 'p0 and p1000 dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.items', '2501', 'rows 2000..4500 left');
CALL tap.query_is('SELECT MIN(id) FROM t.items', '2000', 'oldest row');

-- MAX = 5500, retention 2500: cut 3000 equals the bound of p2000
INSERT INTO t.items (id) WITH RECURSIVE s (n) AS (SELECT 4501 UNION ALL SELECT n + 1 FROM s WHERE n < 5500) SELECT n FROM s;
UPDATE partman.part_config SET retention = '2500', retention_keep_table = 0 WHERE table_name = 'items';
CALL partman.run_maintenance_table('t.items', NULL, FALSE);
CALL tap.partitions_are('t', 'items', 'p3000,p4000,p5000,p6000,p7000,pmax', 'bound equal to the cut expires');
CALL tap.query_is('SELECT COUNT(*) FROM t.items', '2501', 'rows 3000..5500 left');

-- the clock does not matter for id tables
CALL tap.set_now('2035-01-01 00:00:00');
CALL partman.run_maintenance_table('t.items', NULL, FALSE);
CALL tap.partitions_are('t', 'items', 'p3000,p4000,p5000,p6000,p7000,pmax', 'clock far in the future changes nothing');

-- retention 1000: cut 4500, only p3000 (bound 4000) expires; p4000 (bound 5000) holds ids up to 4999
UPDATE partman.part_config SET retention = '1000', retention_keep_table = 0 WHERE table_name = 'items';
CALL partman.run_maintenance_table('t.items', NULL, FALSE);
CALL tap.partitions_are('t', 'items', 'p4000,p5000,p6000,p7000,pmax', 'only p3000 dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.items', '1501', 'rows 4000..5500 left');
CALL tap.log_count_is('t.items', 'retention', 'ok', 3, 'one DROP per expiring run');

-- an empty table has no MAX(id): retention does nothing and logs no error
CREATE TABLE t.empty_ids (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_parent('t.empty_ids', 'id', 'id', '1000', 1);
UPDATE partman.part_config SET retention = '1000', retention_keep_table = 0 WHERE table_name = 'empty_ids';
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.empty_ids'', NULL, FALSE)', 'maintenance on an empty id table with retention');
CALL tap.partitions_are('t', 'empty_ids', 'p0,p1000,pmax', 'nothing dropped');

CALL tap.finish();
