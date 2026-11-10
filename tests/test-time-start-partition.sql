-- time, start_partition: first lower bound in the past or the future, rows before it, maintenance afterwards
CALL tap.plan(24);
CALL tap.set_now('2026-11-10 12:00:00');   -- a Tuesday

-- daily, start in the past: partitions from the start through current day + premake
CREATE TABLE t.past (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_partition(''t.past'', ''created_at'', ''1 day'', ''{"premake": 2, "start_partition": "2026-11-07"}'')', 'daily, start 3 days back');
CALL tap.partitions_are('t', 'past', 'p20261107,p20261108,p20261109,p20261110,p20261111,p20261112,pmax', 'from the start through the current day + 2');
CALL tap.partition_bound_is('t', 'past', 'p20261107', '''2026-11-08 00:00:00''', 'first bound');
CALL tap.partition_bound_is('t', 'past', 'p20261112', '''2026-11-13 00:00:00''', 'last bound');
INSERT INTO t.past (created_at) VALUES ('2026-10-01 08:00:00'), ('2026-11-06 23:59:59'), ('2026-11-07 00:00:00'), ('2026-11-08 00:00:00');
CALL tap.partition_rows_is('t', 'past', 'p20261107', 3, 'rows before the start land in the first partition');
CALL tap.partition_rows_is('t', 'past', 'p20261108', 1, 'the next day starts at 00:00:00');
CALL tap.partition_rows_is('t', 'past', 'pmax', 0, 'pmax empty');

CALL tap.set_now('2026-11-12 09:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'past',
  'p20261107,p20261108,p20261109,p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'maintenance continues from the last bound');
CALL tap.query_is('SELECT start_partition_is_not_stored FROM (SELECT COUNT(*) AS start_partition_is_not_stored FROM information_schema.COLUMNS
                    WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''part_config'' AND COLUMN_NAME LIKE ''start%'') AS c',
                  '0', 'start_partition is an argument, not a column');

-- a time of day in the start is dropped
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.timed (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.timed', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-11-09 15:30:00"}');
CALL tap.partitions_are('t', 'timed', 'p20261109,p20261110,p20261111,pmax', '15:30 start gives the partition of that day');

-- monthly
CREATE TABLE t.months (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.months', 'created_at', 'monthly', '{"premake": 1, "start_partition": "2026-08-15"}');
CALL tap.partitions_are('t', 'months', 'p202608,p202609,p202610,p202611,p202612,pmax', 'mid-August start gives August through December');
CALL tap.partition_bound_is('t', 'months', 'p202608', '''2026-09-01 00:00:00''', 'first bound is the 1st');
CALL tap.partition_bound_is('t', 'months', 'p202612', '''2027-01-01 00:00:00''', 'last bound across the year end');

-- weekly: a Wednesday start gives the Monday before
CREATE TABLE t.weeks (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.weeks', 'created_at', 'weekly', '{"premake": 1, "start_partition": "2026-11-04"}');
CALL tap.partitions_are('t', 'weeks', 'p20261102,p20261109,p20261116,pmax', 'Wednesday 11-04 starts on Monday 11-02');

-- 2 weeks: the grid is two weeks from the Monday of the start
CREATE TABLE t.fortnights (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.fortnights', 'created_at', '2 week', '{"premake": 1, "start_partition": "2026-10-14"}');
CALL tap.partitions_are('t', 'fortnights', 'p20261012,p20261026,p20261109,p20261123,pmax', 'two-week steps from Monday 10-12');
CALL tap.partition_bound_is('t', 'fortnights', 'p20261123', '''2026-12-07 00:00:00''', 'last bound');

-- hourly
CREATE TABLE t.hours (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.hours', 'created_at', '6 hour', '{"premake": 1, "start_partition": "2026-11-09 07:00:00"}');
CALL tap.partitions_are('t', 'hours',
  'p20261109_060000,p20261109_120000,p20261109_180000,p20261110_000000,p20261110_060000,p20261110_120000,p20261110_180000,pmax',
  '07:00 start on the 6 hour grid gives 06:00, through the current slot + 1');

-- DATE column and a datetime string
CREATE TABLE t.dates (id BIGINT NOT NULL AUTO_INCREMENT, d DATE NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_partition('t.dates', 'd', '1 day', '{"premake": 1, "start_partition": "2026-11-09 23:00:00"}');
CALL tap.partitions_are('t', 'dates', 'p20261109,p20261110,p20261111,pmax', 'DATE column');
CALL tap.partition_bound_is('t', 'dates', 'p20261109', '''2026-11-10''', 'DATE bound without time');

-- start in the future: premake partitions after the start, nothing for the days in between
CREATE TABLE t.future (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.future', 'created_at', '1 day', '{"premake": 2, "start_partition": "2027-01-01"}');
CALL tap.partitions_are('t', 'future', 'p20270101,p20270102,p20270103,pmax', 'future start: start + premake');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'future', 'p20270101,p20270102,p20270103,pmax', 'maintenance adds nothing while the start is ahead');
CALL tap.set_now('2027-01-02 10:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'future', 'p20270101,p20270102,p20270103,p20270104,pmax', 'on the second day one is added');

-- retention counts from the clock whatever the start
CALL tap.set_now('2026-11-10 12:00:00');
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 0 WHERE table_name = 'past';
CALL partman.run_maintenance_table('t.past', NULL, FALSE);
CALL tap.has_partition('t', 'past', 'p20261108', 'only the expired first partition goes, next stays');
CALL tap.hasnt_partition('t', 'past', 'p20261107', 'expired first partition dropped');

CALL tap.finish();
