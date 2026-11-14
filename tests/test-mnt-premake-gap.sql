-- premake is measured from now but fills contiguously from the last existing partition: a table already ahead gets
-- nothing, a table that fell behind gets every missing partition without a hole. An interval changed later keeps
-- the layout contiguous (pg_partman #809) and partition_gap_fill brings old wide partitions back to one size.
-- A scheduler that was down for months is refused once (max_partitions_per_run), changes nothing and recovers
-- with one call after the limit is raised.
CALL tap.plan(26);
CALL tap.set_now('2026-11-01 12:00:00');
SET @partman_quiet = 1;

-- already ahead: a lower premake adds nothing
CREATE TABLE t.g1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.g1', 'c', '1 day', '{"premake": 6}');
CALL tap.partitions_are('t', 'g1', 'p20261101,p20261102,p20261103,p20261104,p20261105,p20261106,p20261107,pmax', 'setup: premake 6 from 2026-11-01');
UPDATE partman.part_config SET premake = 2 WHERE table_name = 'g1';
CALL tap.set_now('2026-11-03 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'g1', 'p20261101,p20261102,p20261103,p20261104,p20261105,p20261106,p20261107,pmax', 'table already ahead of now + premake: nothing created');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''g1'' AND action = ''premake'' AND status = ''ok''', '0', 'and no premake row logged');

-- the scheduler skipped 17 days: one run creates all of them, contiguous, up to now + premake
CALL tap.set_now('2026-11-20 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'g1', 'p20261101,p20261102,p20261103,p20261104,p20261105,p20261106,p20261107,p20261108,p20261109,p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,p20261121,p20261122,pmax', 'after 17 days without maintenance one run fills the whole gap');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''g1'' AND action = ''premake'' AND status = ''ok''', '1', 'in a single statement');

-- the interval changed from a day to a week: the next partitions continue from the last bound, with no hole
UPDATE partman.part_config SET partition_interval = '1 week' WHERE table_name = 'g1';
CALL tap.set_now('2026-12-10 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'g1', 'p20261101,p20261102,p20261103,p20261104,p20261105,p20261106,p20261107,p20261108,p20261109,p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,p20261121,p20261122,p20261123,p20261130,p20261207,p20261214,p20261221,pmax', 'daily partitions stay, weekly ones follow from the last bound');
CALL tap.partition_bound_is('t', 'g1', 'p20261122', '''2026-11-23 00:00:00''', 'the last daily partition ends where the first weekly one starts');
CALL tap.partition_bound_is('t', 'g1', 'p20261123', '''2026-11-30 00:00:00''', 'the first weekly partition spans seven days');
INSERT INTO t.g1 (c) VALUES ('2026-11-05 05:00:00'), ('2026-11-29 05:00:00'), ('2026-12-03 05:00:00'), ('2026-12-20 05:00:00');
CALL tap.query_is('SELECT COUNT(*) FROM t.g1 PARTITION (pmax)', '0', 'rows of every era land in a real partition, none in pmax');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''g1'' AND status IN (''error'', ''alert'')', '0', 'no error or alert for the interval change');

-- id table: interval 10 -> 100 -> 10 (pg_partman #809)
CALL tap.set_now('2026-11-01 12:00:00');
CREATE TABLE t.n1 (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n1', 'id', '10', '{"premake": 2}');
INSERT INTO t.n1 VALUES (5), (15), (25);
CALL partman.run_maintenance_table('t.n1', NULL, 0);
CALL tap.partitions_are('t', 'n1', 'p0,p10,p20,p30,p40,pmax', 'id table, interval 10, premake 2 after the highest id');
UPDATE partman.part_config SET partition_interval = '100' WHERE table_name = 'n1';
INSERT INTO t.n1 VALUES (45);
CALL partman.run_maintenance_table('t.n1', NULL, 0);
CALL tap.partitions_are('t', 'n1', 'p0,p10,p20,p30,p40,p50,p150,p250,pmax', 'interval 100: new partitions are 100 wide and start where the last one ended');
CALL tap.partition_bound_is('t', 'n1', 'p50', '150', 'p50 holds ids 50 to 149 (not aligned to 100)');
UPDATE partman.part_config SET partition_interval = '10' WHERE table_name = 'n1';
INSERT INTO t.n1 VALUES (150), (99);
CALL partman.run_maintenance_table('t.n1', NULL, 0);
CALL tap.query_is('SELECT COUNT(*) FROM t.n1 PARTITION (pmax)', '0', 'back to 10: no row in pmax');
CALL tap.query_is('SELECT COUNT(*) FROM t.n1', '6', 'no row lost across the changes');
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.n1'', FALSE)', 'gap fill after the interval went back');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''n1'' AND PARTITION_NAME IN (''p60'', ''p150'', ''p240'', ''p250'')', '4', 'the wide partitions are split back to 10 wide');
CALL tap.query_is('SELECT COUNT(*) FROM t.n1', '6', 'rows intact after the gap fill');

-- scheduler down for 11 months: one run is refused, nothing created, then recovered
CREATE TABLE t.g2 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL tap.set_now('2026-01-01 12:00:00');
CALL partman.create_partition('t.g2', 'c', '1 day', '{"premake": 4}');
CALL tap.set_now('2026-12-01 12:00:00');
CALL partman.run_maintenance_table('t.g2', NULL, 0);
CALL tap.partitions_are('t', 'g2', 'p20260101,p20260102,p20260103,p20260104,p20260105,pmax', 'more than max_partitions_per_run needed: nothing is created');
CALL tap.query_is('SELECT status FROM partman.part_log WHERE table_name = ''g2'' AND action = ''premake'' ORDER BY id DESC LIMIT 1', 'alert', 'the refusal is an alert, not an error');
CALL tap.query_is('SELECT message LIKE ''more than max_partitions_per_run (100) partitions needed; nothing created.%raise the limit%'' FROM partman.part_log WHERE table_name = ''g2'' AND action = ''premake'' AND status = ''alert''', '1', 'and the message names the limit and the way out');
CALL partman.run_maintenance_table('t.g2', NULL, 0);
CALL tap.partition_count_is('t', 'g2', 6, 'a second run is refused the same way (no partial progress)');
CALL tap.query_is('SELECT alerts_24h FROM partman.status WHERE table_name = ''g2''', '2', 'the status view counts the alerts');
UPDATE partman.part_config SET max_partitions_per_run = 400 WHERE table_name = 'g2';
CALL partman.run_maintenance_table('t.g2', NULL, 0);
CALL tap.has_partition('t', 'g2', 'p20261205', 'with the limit raised one call creates everything up to now + premake');
CALL tap.partition_count_is('t', 'g2', 340, '339 daily partitions plus pmax');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''g2'' AND status = ''error''', '0', 'no error on the way');
CALL tap.finish();
