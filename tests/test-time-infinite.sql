-- time, infinite_time_partitions: premake from NOW() (1) or from MAX(control) (0)
CALL tap.plan(14);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.inf1 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.fin  (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.tog  (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.dt   (id BIGINT NOT NULL AUTO_INCREMENT, d DATE NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_partition('t.inf1', 'created_at', '1 day', '{"premake": 2}');
CALL partman.create_partition('t.fin', 'created_at', '1 day', '{"premake": 2, "infinite_time_partitions": false}');
CALL partman.create_partition('t.tog', 'created_at', '1 day', '{"premake": 2, "infinite_time_partitions": false}');
CALL partman.create_partition('t.dt', 'd', '1 day', '{"premake": 1, "infinite_time_partitions": false}');

CALL tap.query_is('SELECT infinite_time_partitions FROM partman.part_config WHERE table_name = ''inf1''', '1', 'default is 1');
CALL tap.query_is('SELECT infinite_time_partitions FROM partman.part_config WHERE table_name = ''fin''', '0', 'false is stored as 0');
CALL tap.partitions_are('t', 'inf1', 'p20261110,p20261111,p20261112,pmax', 'creation uses today whatever the flag');
CALL tap.partitions_are('t', 'fin', 'p20261110,p20261111,p20261112,pmax', 'same layout with the flag off');

INSERT INTO t.fin (created_at) VALUES ('2026-11-12 10:00:00');
INSERT INTO t.dt (d) VALUES ('2026-11-11');

-- ten days later, nothing written since
CALL tap.set_now('2026-11-20 12:00:00');
CALL partman.run_maintenance();
CALL tap.partition_count_is('t', 'inf1', 14, 'flag 1: 11-10 through 11-22 follow the clock');
CALL tap.partitions_are('t', 'fin', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'flag 0: premake 2 past the newest row (11-12)');
CALL tap.partitions_are('t', 'tog', 'p20261110,p20261111,p20261112,pmax', 'flag 0, empty table: no new partitions');
CALL tap.partitions_are('t', 'dt', 'p20261110,p20261111,p20261112,pmax', 'DATE column, flag 0: premake 2 past 11-11');
CALL tap.query_is('SELECT maintenance_last_run FROM partman.part_config WHERE table_name = ''tog''', '2026-11-20 12:00:00', 'the empty table counts as a successful run');

-- new rows move the horizon
INSERT INTO t.fin (created_at) VALUES ('2026-11-14 01:00:00');
CALL partman.run_maintenance_table('t.fin', NULL, FALSE);
CALL tap.partition_count_is('t', 'fin', 8, 'row on 11-14 extends to 11-16');
INSERT INTO t.fin (created_at) VALUES ('2026-11-25 08:00:00');
CALL partman.run_maintenance_table('t.fin', NULL, FALSE);
CALL tap.partition_count_is('t', 'fin', 19, 'a row in pmax: partitions through 11-27 cover it');
CALL tap.partition_rows_is('t', 'fin', 'p20261125', 1, 'the row left pmax');
CALL tap.partition_rows_is('t', 'fin', 'pmax', 0, 'pmax empty');

-- turning the flag on
UPDATE partman.part_config SET infinite_time_partitions = 1 WHERE table_name = 'tog';
CALL partman.run_maintenance_table('t.tog', NULL, FALSE);
CALL tap.partition_count_is('t', 'tog', 14, 'after the flag is set the table follows the clock');

CALL tap.finish();
