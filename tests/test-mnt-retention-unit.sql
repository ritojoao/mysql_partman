-- Retention with a wrong or odd value never drops recent data (pg_partman #811: a bare number was read as
-- seconds and dropped everything). Numeric-only, zero, negative and malformed values are refused (nothing changes);
-- a retention shorter than the partition interval only drops partitions that lie wholly before now - retention.
CALL tap.plan(27);
CALL tap.set_now('2026-11-01 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.u (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.u', 'c', '1 day', '{"premake": 1}');
CALL tap.set_now('2026-11-12 12:00:00');
CALL partman.run_maintenance_table('t.u', NULL, 0);
INSERT INTO t.u (c) VALUES ('2026-11-01 05:00:00'), ('2026-11-05 05:00:00'), ('2026-11-10 05:00:00'),
                           ('2026-11-11 05:00:00'), ('2026-11-12 05:00:00'), ('2026-11-12 11:00:00');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''u'' AND PARTITION_ORDINAL_POSITION IN (1, 12, 13, 14)',
                  'p20261101,p20261112,p20261113,pmax', 'setup: p20261101 ... p20261113, pmax');
SET @layout = (SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'u');

-- 1. bare number (no unit)
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.u'', ''30'', 0, NULL, FALSE)', '^partman: invalid time interval: 30$', 'retention ''30'' (no unit) is refused');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.u'', ''2592000'', 1, NULL, FALSE)', '^partman: invalid time interval', 'retention in seconds as a bare number is refused');
CALL tap.throws_ok('CALL partman.drop_partition(''t.u'', ''{"retention": "30"}'')', '^partman: invalid time interval: 30$', 'drop_partition options: ''30'' is refused');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) = @layout FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''u''', '1', 'layout unchanged after the refusals');
CALL tap.query_is('SELECT COUNT(*) FROM t.u', '6', 'no row lost after the refusals');

-- 2. zero, negative, fractional, text, none
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.u'', ''0 days'', 0, NULL, FALSE)', '^partman: invalid time interval: 0 days$', 'retention ''0 days'' is refused');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.u'', ''-3 days'', 0, NULL, FALSE)', '^partman: invalid time interval: -3 days$', 'negative retention is refused');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.u'', ''1.5 days'', 0, NULL, FALSE)', '^partman: invalid time interval', 'fractional retention is refused');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.u'', ''soon'', 0, NULL, FALSE)', '^partman: invalid time interval: soon$', 'text retention is refused');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.u'', NULL, 0, NULL, FALSE)', '^partman: no retention', 'no retention given and none configured: refused');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) = @layout FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''u''', '1', 'layout unchanged after zero, negative and text');

-- 3. a bad configured retention: maintenance logs the error for the table, drops nothing, still does the premake
UPDATE partman.part_config SET retention = '30' WHERE table_name = 'u';
CALL tap.set_now('2026-11-13 12:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''u'' AND status = ''error'' AND message LIKE ''%invalid time interval: 30%''', '1', 'configured retention ''30'': error logged for the table');
CALL tap.query_is('SELECT COUNT(*) FROM t.u', '6', 'configured retention ''30'': no row lost');
CALL tap.has_partition('t', 'u', 'p20261101', 'configured retention ''30'': the oldest partition is still there');
CALL tap.has_partition('t', 'u', 'p20261114', 'configured retention ''30'': the premake still ran');
UPDATE partman.part_config SET retention = '0 days' WHERE table_name = 'u';
CALL tap.set_now('2026-11-14 12:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM t.u', '6', 'configured retention ''0 days'': no row lost');
CALL tap.has_partition('t', 'u', 'p20261101', 'configured retention ''0 days'': nothing dropped');
UPDATE partman.part_config SET retention = NULL WHERE table_name = 'u';

-- 4. a retention shorter than the interval: only partitions wholly older than now - retention go
CALL tap.set_now('2026-11-12 12:00:00');
CALL partman.drop_partition_time('t.u', '12 hours', 0, NULL, FALSE);
CALL tap.query_is('SELECT MIN(PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''u''', 'p20261112', '12 hours on a 1 day table: cutoff 2026-11-12 00:00, p20261111 and older dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.u WHERE c >= ''2026-11-12''', '2', 'the rows of the day of the cutoff survive');
CALL tap.query_is('SELECT COUNT(*) FROM t.u WHERE c < ''2026-11-12''', '0', 'the older rows are gone (keep_table 0)');

-- weekly table, retention of one day: a partition that still holds the last day is kept
CALL tap.set_now('2026-11-12 12:00:00');
CREATE TABLE t.wk (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.wk', 'c', '1 week', '{"premake": 1}');
CALL tap.set_now('2026-12-12 12:00:00');
CALL partman.run_maintenance_table('t.wk', NULL, 0);
INSERT INTO t.wk (c) VALUES ('2026-12-11 12:00:00'), ('2026-12-12 11:00:00'), ('2026-11-30 12:00:00');
CALL partman.drop_partition_time('t.wk', '1 day', 0, NULL, FALSE);
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''wk'' AND PARTITION_ORDINAL_POSITION <= 2',
                  'p20261207,p20261214', '1 day retention on weekly partitions: the week of now - 1 day is kept');
CALL tap.query_is('SELECT COUNT(*) FROM t.wk WHERE c >= ''2026-12-07''', '2', 'rows of the last days kept');

-- the last partition before pmax is never dropped, however short the retention
CALL partman.drop_partition_time('t.wk', '1 hour', 0, NULL, FALSE);
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''wk'' AND PARTITION_NAME <> ''pmax''', '2', '1 hour retention: the partition holding now and the next one stay');

-- id tables: only an integer
CALL tap.set_now('2026-11-12 12:00:00');
CREATE TABLE t.ui (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.ui', 'id', '100', '{"premake": 1}');
INSERT INTO t.ui VALUES (5), (150), (250);
CALL partman.run_maintenance_table('t.ui', NULL, 0);
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.ui'', ''0'', 0, NULL, FALSE)', '^partman: invalid id interval: 0$', 'id retention 0 is refused');
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.ui'', ''1 day'', 0, NULL, FALSE)', '^partman: invalid id interval: 1 day$', 'id retention with a time unit is refused');
CALL tap.query_is('SELECT COUNT(*) FROM t.ui', '3', 'id table: no row lost');
CALL tap.finish();
