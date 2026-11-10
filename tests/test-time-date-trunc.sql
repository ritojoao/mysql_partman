-- time, date_trunc_interval: alignment of the first partition at creation
CALL tap.plan(21);
CALL tap.set_now('2026-11-10 13:25:00');   -- a Tuesday

-- 1 hour truncated to the day: from midnight through current hour + premake
CREATE TABLE t.h (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.h', 'created_at', '1 hour', '{"premake": 2, "date_trunc_interval": "day"}');
CALL tap.partition_count_is('t', 'h', 17, '16 hourly partitions + pmax');
CALL tap.has_partition('t', 'h', 'p20261110_000000', 'starts at midnight');
CALL tap.partition_bound_is('t', 'h', 'p20261110_150000', '''2026-11-10 16:00:00''', 'last bound is 16:00');
CALL tap.query_is('SELECT date_trunc_interval FROM partman.part_config WHERE table_name = ''h''', 'day', 'stored');

CALL tap.set_now('2026-11-10 14:10:00');
CALL partman.run_maintenance_table('t.h', NULL, FALSE);
CALL tap.has_partition('t', 'h', 'p20261110_160000', 'maintenance adds the next hour on the same grid');
CALL tap.partition_count_is('t', 'h', 18, 'one added');
CALL tap.set_now('2026-11-10 13:25:00');

-- 2 week truncated to the month: first partition on the 1st
CREATE TABLE t.f (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.f', 'created_at', '2 week', '{"premake": 1, "date_trunc_interval": "month"}');
CALL tap.partitions_are('t', 'f', 'p20261101,p20261115,p20261129,pmax', 'fortnights counted from 11-01');
CALL tap.partition_bound_is('t', 'f', 'p20261101', '''2026-11-15 00:00:00''', 'first bound');

-- 3 month truncated to the quarter
CREATE TABLE t.q (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.q', 'created_at', '3 month', '{"premake": 1, "date_trunc_interval": "quarter"}');
CALL tap.partitions_are('t', 'q', 'p202610,p202701,p202704,pmax', 'quarters from October');

-- 1 month truncated to the year
CREATE TABLE t.y (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.y', 'created_at', '1 month', '{"premake": 1, "date_trunc_interval": "year"}');
CALL tap.partitions_are('t', 'y', 'p202601,p202602,p202603,p202604,p202605,p202606,p202607,p202608,p202609,p202610,p202611,p202612,pmax', 'January through the current month + 1');

-- 1 day truncated to the week: Monday
CREATE TABLE t.w (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.w', 'created_at', '1 day', '{"premake": 1, "date_trunc_interval": "week"}');
CALL tap.partitions_are('t', 'w', 'p20261109,p20261110,p20261111,pmax', 'from Monday 11-09');

-- start_partition is aligned by the truncation
CREATE TABLE t.s (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.s', 'created_at', '1 month', '{"premake": 1, "start_partition": "2026-02-20", "date_trunc_interval": "month"}');
CALL tap.partition_count_is('t', 's', 12, 'February through December + pmax');
CALL tap.has_partition('t', 's', 'p202602', 'first is February');
CALL tap.partition_bound_is('t', 's', 'p202602', '''2026-03-01 00:00:00''', 'February ends on the 1st');

-- case-insensitive, stored in lower case
CREATE TABLE t.u (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.u', 'created_at', '1 day', '{"premake": 1, "date_trunc_interval": "MONTH"}');
CALL tap.query_is('SELECT date_trunc_interval FROM partman.part_config WHERE table_name = ''u''', 'month', 'MONTH is stored as month');
CALL tap.has_partition('t', 'u', 'p20261101', 'first partition on the 1st');

-- rejections
CREATE TABLE t.r (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.throws_ok('CALL partman.create_partition(''t.r'', ''created_at'', ''1 month'', ''{"date_trunc_interval": "day"}'')',
                   '^partman: option date_trunc_interval day is finer than the interval unit month', 'finer than the interval');
CALL tap.throws_ok('CALL partman.create_partition(''t.r'', ''created_at'', ''1 day'', ''{"date_trunc_interval": "decade"}'')',
                   '^partman: option date_trunc_interval must be one of', 'unknown unit');
CALL tap.throws_ok('CALL partman.create_partition(''t.r'', ''created_at'', ''1 day'', ''{"date_trunc_interval": 5}'')',
                   '^partman: option date_trunc_interval', 'wrong type');
CREATE TABLE t.ri (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_partition(''t.ri'', ''id'', ''1000'', ''{"date_trunc_interval": "day"}'')',
                   '^partman: option date_trunc_interval is only for time partitioning', 'not for id');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''r'', ''ri'')', '0', 'nothing registered by the rejections');

CALL tap.finish();
