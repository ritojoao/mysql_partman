-- time: month ends, leap day, year end, Monday week start, midnight edge, hourly retention across midnight
CALL tap.plan(26);

-- month end: partitions start on the 1st, so Jan 31 does not drift
CREATE TABLE t.m (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2027-01-31 23:59:59');
CALL tap.lives_ok('CALL partman.create_parent(''t.m'', ''created_at'', ''time'', ''1 month'', 3)', 'month: create on Jan 31');
CALL tap.partitions_are('t', 'm', 'p202701,p202702,p202703,p202704,pmax', 'month: January through April');
CALL tap.partition_bound_is('t', 'm', 'p202701', '''2027-02-01 00:00:00''', 'month: January ends on Feb 1');
INSERT INTO t.m (created_at) VALUES ('2027-01-31 23:59:59'), ('2027-02-01 00:00:00');
CALL tap.partition_rows_is('t', 'm', 'p202701', 1, 'month: Jan 31 23:59:59 in January');
CALL tap.partition_rows_is('t', 'm', 'p202702', 1, 'month: Feb 1 00:00:00 in February');
CALL tap.set_now('2027-02-28 12:00:00');
CALL partman.run_maintenance();
CALL tap.partition_bound_is('t', 'm', 'p202705', '''2027-06-01 00:00:00''', 'month: Feb 28 (last day, not leap) adds May');
CALL tap.set_now('2027-03-31 12:00:00');
CALL partman.run_maintenance();
CALL tap.partition_bound_is('t', 'm', 'p202706', '''2027-07-01 00:00:00''', 'month: Mar 31 adds June');

-- leap day
CREATE TABLE t.l (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2028-02-28 12:00:00');
CALL tap.lives_ok('CALL partman.create_parent(''t.l'', ''created_at'', ''time'', ''1 day'', 2)', 'leap: create on Feb 28');
CALL tap.partitions_are('t', 'l', 'p20280228,p20280229,p20280301,pmax', 'leap: Feb 29 exists');
CALL tap.partition_bound_is('t', 'l', 'p20280228', '''2028-02-29 00:00:00''', 'leap: Feb 28 ends on Feb 29');
CALL tap.partition_bound_is('t', 'l', 'p20280229', '''2028-03-01 00:00:00''', 'leap: Feb 29 ends on Mar 1');
INSERT INTO t.l (created_at) VALUES ('2028-02-29 23:59:59');
CALL tap.partition_rows_is('t', 'l', 'p20280229', 1, 'leap: last second of Feb 29');

-- year end rollover, daily and yearly
CREATE TABLE t.y (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2026-12-30 08:00:00');
CALL tap.lives_ok('CALL partman.create_parent(''t.y'', ''created_at'', ''time'', ''1 day'', 3)', 'year end: create on Dec 30');
CALL tap.partitions_are('t', 'y', 'p20261230,p20261231,p20270101,p20270102,pmax', 'year end: rolls into January');
CALL tap.partition_bound_is('t', 'y', 'p20261231', '''2027-01-01 00:00:00''', 'year end: Dec 31 ends on Jan 1');
CREATE TABLE t.yy (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2026-12-31 23:59:59');
CALL tap.lives_ok('CALL partman.create_parent(''t.yy'', ''created_at'', ''time'', ''1 year'', 1)', 'year end: yearly on Dec 31 23:59:59');
CALL tap.partitions_are('t', 'yy', 'p2026,p2027,pmax', 'year end: current year is 2026');

-- week starts on Monday
CREATE TABLE t.w_sun (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.w_mon (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2026-11-15 23:59:59');  -- Sunday
CALL partman.create_parent('t.w_sun', 'created_at', 'time', '1 week', 1);
CALL tap.set_now('2026-11-16 00:00:00');  -- Monday
CALL partman.create_parent('t.w_mon', 'created_at', 'time', '1 week', 1);
CALL tap.partitions_are('t', 'w_sun', 'p20261109,p20261116,pmax', 'week: Sunday 23:59:59 belongs to the week of Monday the 9th');
CALL tap.partitions_are('t', 'w_mon', 'p20261116,p20261123,pmax', 'week: Monday 00:00:00 starts a new week');

-- midnight edge, hourly
CREATE TABLE t.h_a (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.h_b (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2026-11-09 23:59:59');
CALL partman.create_parent('t.h_a', 'created_at', 'time', '1 hour', 1);
CALL tap.set_now('2026-11-10 00:00:00');
CALL partman.create_parent('t.h_b', 'created_at', 'time', '1 hour', 1);
CALL tap.partitions_are('t', 'h_a', 'p20261109_230000,p20261110_000000,pmax', 'midnight: 23:59:59 is still the 23:00 hour');
CALL tap.partition_bound_is('t', 'h_a', 'p20261109_230000', '''2026-11-10 00:00:00''', 'midnight: 23:00 hour ends at midnight');
CALL tap.partitions_are('t', 'h_b', 'p20261110_000000,p20261110_010000,pmax', 'midnight: 00:00:00 starts the new day');

-- hourly retention across the day boundary
CREATE TABLE t.r (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2026-11-10 22:30:00');
CALL partman.create_parent('t.r', 'created_at', 'time', '1 hour', 1);
INSERT INTO t.r (created_at) VALUES ('2026-11-10 22:15:00'), ('2026-11-10 23:15:00');
UPDATE partman.part_config SET retention = '3 hour', retention_keep_table = 0 WHERE table_name = 'r';
CALL tap.set_now('2026-11-11 02:30:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'r',
  'p20261110_230000,p20261111_000000,p20261111_010000,p20261111_020000,p20261111_030000,pmax',
  'retention: cut 23:30 drops the 22:00 hour only');
CALL tap.query_is('SELECT COUNT(*) FROM t.r', '1', 'retention: 23:15 row survives');
CALL tap.set_now('2026-11-11 03:30:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'r',
  'p20261111_000000,p20261111_010000,p20261111_020000,p20261111_030000,p20261111_040000,pmax',
  'retention: cut 00:30 drops the 23:00 hour, bound equal to midnight');
CALL tap.query_is('SELECT COUNT(*) FROM t.r', '0', 'retention: rows from the previous day are gone');
CALL tap.finish();
