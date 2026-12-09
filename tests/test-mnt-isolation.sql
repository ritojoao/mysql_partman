-- Failure isolation: a managed table that was renamed, dropped, un-partitioned or lost its pmax outside partman
-- does not abort run_maintenance for the others. The error goes to part_log with the table, the call returns
-- normally, the lock is released and the table recovers once it is repaired (pg_partman #860, p_skip_on_error).
CALL tap.plan(24);
CALL tap.set_now('2026-11-12 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.f_ren   (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.f_drop  (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.f_flat  (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.f_nomax (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.f_ok1   (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.f_ok2   (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.f_ren',   'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.f_drop',  'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.f_flat',  'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.f_nomax', 'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.f_ok1',   'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.f_ok2',   'c', '1 day', '{"premake": 1, "retention": "2 days"}');

-- break four of them behind the product's back; f_ok1 sorts after the broken ones by name and by id
RENAME TABLE t.f_ren TO t.f_ren_moved;
DROP TABLE t.f_drop;
ALTER TABLE t.f_flat REMOVE PARTITIONING;
ALTER TABLE t.f_nomax DROP PARTITION pmax;
SET @nomax = (SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'f_nomax');

CALL tap.set_now('2026-11-15 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance returns normally with four broken tables');
CALL tap.partitions_are('t', 'f_ok1', 'p20261112,p20261113,p20261114,p20261115,p20261116,pmax', 'f_ok1 maintained');
CALL tap.partitions_are('t', 'f_ok2', 'p20261113,p20261114,p20261115,p20261116,pmax', 'f_ok2 maintained, its retention applied');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '4', 'four errors logged');
CALL tap.query_is('SELECT GROUP_CONCAT(DISTINCT table_name ORDER BY table_name) FROM partman.part_log WHERE status = ''error''',
                  'f_drop,f_flat,f_nomax,f_ren', 'each error names its table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error'' AND table_schema = ''t'' AND config_id IS NOT NULL AND action = ''maintenance''', '4', 'with schema, config id and the maintenance action');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error'' AND (message IS NULL OR message = '''')', '0', 'and a message');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE maintenance_last_run IS NOT NULL', '2', 'only the two good tables record a last run');
CALL tap.query_is('SELECT GROUP_CONCAT(table_name ORDER BY table_name) FROM partman.status WHERE last_status = ''error''', 'f_drop,f_flat,f_nomax,f_ren', 'the status view flags the four');
CALL tap.query_is('SELECT GROUP_CONCAT(table_name ORDER BY table_name) FROM partman.status WHERE last_status = ''ok''', 'f_ok1,f_ok2', 'and shows the two good ones as ok');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.maintenance'')', '1', 'lock released');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''maintenance'' AND status = ''skip''', '0', 'no skip row: the failures were real errors');

-- the broken tables are not touched
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''f_ren_moved''', '1', 'the renamed table was left alone');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) = @nomax FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''f_nomax''', '1', 'f_nomax layout is not rewritten');

-- the next run keeps going: errors again for the same four, and a second good run for the others
CALL tap.set_now('2026-11-16 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'second run also returns normally');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '8', 'four more errors');
CALL tap.has_partition('t', 'f_ok1', 'p20261117', 'good tables keep advancing');

-- the same inside a schema run and a single table run
CALL tap.lives_ok('CALL partman.run_maintenance_schema(''t'')', 'run_maintenance_schema survives the broken tables');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '12', 'and logs them again');

-- repair the renamed table: the next run maintains it
RENAME TABLE t.f_ren_moved TO t.f_ren;
CALL tap.set_now('2026-11-17 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'f_ren', 'p20261118', 'the repaired table is maintained again');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '15', 'the other three still error');
CALL tap.query_is('SELECT last_status FROM partman.status WHERE table_name = ''f_ren''', 'ok', 'f_ren is ok in the status view');

-- a failed retention (archive table with rows) on one table does not stop the next table
CREATE TABLE t.f_arch (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL tap.set_now('2026-11-01 12:00:00');
CALL partman.create_partition('t.f_arch', 'c', '1 day', '{"premake": 1, "retention": "2 days", "retention_keep_table": 1, "retention_schema": "t_archive"}');
INSERT INTO t.f_arch (c) VALUES ('2026-11-01 05:00:00');
CREATE TABLE t_archive.f_arch_p20261101 LIKE t.f_arch;
ALTER TABLE t_archive.f_arch_p20261101 REMOVE PARTITIONING;
INSERT INTO t_archive.f_arch_p20261101 (c) VALUES ('2026-10-30 00:00:00');
CALL tap.set_now('2026-11-17 12:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM t.f_arch WHERE c < ''2026-11-02''', '1', 'f_arch: the row was not lost to the refused archive');
CALL tap.has_partition('t', 'f_ok1', 'p20261118', 'and the other tables still advanced in that run');
CALL tap.finish();
