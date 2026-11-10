-- run_maintenance: maintenance_order, isolation, maintenance_last_run and run_id
CALL tap.plan(16);
CALL tap.set_now('2026-11-10 12:00:00');

-- created out of order on purpose
CREATE TABLE t.nb (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.z  (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t_archive.nc (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.m  (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.na (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t_archive.q (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.a  (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.nb', 'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.z', 'c', '1 day', '{"premake": 1, "maintenance_order": 1}');
CALL partman.create_partition('t_archive.nc', 'c', '1 day', '{"premake": 1, "maintenance_order": null}');
CALL partman.create_partition('t.m', 'c', '1 day', '{"premake": 1, "maintenance_order": -5}');
CALL partman.create_partition('t.na', 'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t_archive.q', 'c', '1 day', '{"premake": 1, "maintenance_order": 0}');
CALL partman.create_partition('t.a', 'c', '1 day', '{"premake": 1, "maintenance_order": 1}');

CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''create_parent'' AND run_id IS NOT NULL', '0', 'create_partition rows have no run_id');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE maintenance_last_run IS NOT NULL', '0', 'last_run empty before the first run');

-- first run: every table adds one partition, so each logs one premake row
CALL tap.set_now('2026-11-11 12:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(table_schema, ''.'', table_name) ORDER BY id) FROM partman.part_log WHERE action = ''premake'' AND status = ''ok''',
                  't.m,t_archive.q,t.a,t.z,t.na,t.nb,t_archive.nc', 'order: -5, 0, 1 (a before z), then NULL by schema and name');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE maintenance_last_run = ''2026-11-11 12:00:00''', '7', 'last_run = NOW() on every success');
SET @r1 = (SELECT MAX(run_id) FROM partman.part_log);
CALL tap.query_is('SELECT COUNT(DISTINCT run_id) FROM partman.part_log WHERE action = ''premake''', '1', 'one run_id for the whole call');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE run_id = @r1', '7', 'all seven rows carry it');

-- second run with two broken tables: a (bad interval) and z (dropped)
UPDATE partman.part_config SET partition_interval = 'garbage' WHERE table_name = 'a';
DROP TABLE t.z;
CALL tap.set_now('2026-11-12 12:00:00');
CALL partman.run_maintenance();
SET @r2 = (SELECT MAX(run_id) FROM partman.part_log);
CALL tap.query_is('SELECT @r2 - @r1', '1', 'the next call gets the next run_id');
CALL tap.query_is('SELECT GROUP_CONCAT(table_name ORDER BY table_name) FROM partman.part_config WHERE maintenance_last_run IS NULL', 'a,z', 'last_run NULL for the two failures');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE maintenance_last_run = ''2026-11-12 12:00:00''', '5', 'the other five succeeded');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''premake'' AND status = ''ok'' AND run_id = @r2', '5', 'the five kept going after the errors');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error'' AND run_id = @r2', '2', 'both errors logged under the run');
CALL tap.query_is('SELECT COUNT(DISTINCT run_id) FROM partman.part_log WHERE run_id >= @r2', '1', 'the second call has a single run_id');

-- fixing a restores last_run
UPDATE partman.part_config SET partition_interval = '1 day' WHERE table_name = 'a';
CALL tap.set_now('2026-11-13 12:00:00');
CALL partman.run_maintenance_table('t.a', NULL, FALSE);
CALL tap.query_is('SELECT maintenance_last_run FROM partman.part_config WHERE table_name = ''a''', '2026-11-13 12:00:00', 'success sets it again');

-- dry run: rows carry a run_id, last_run stays
CALL tap.set_now('2026-11-14 12:00:00');
CALL partman.run_maintenance_table('t.m', NULL, TRUE);
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''dry_run'' AND run_id > @r2', '1', 'dry run row has a newer run_id');
CALL tap.query_is('SELECT maintenance_last_run FROM partman.part_config WHERE table_name = ''m''', '2026-11-12 12:00:00', 'dry run leaves last_run alone');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''m'' AND maintenance_last_run IS NOT NULL', '1', 'still set');

CALL tap.finish();
