-- Time zone and daylight-saving edges of TIMESTAMP partitioning (part_config.time_zone) and of integer epoch tables.
-- New here, not asserted by test-timestamp.sql, test-adopt-unix-timestamp.sql or the epoch tests:
--   * half-hour and 45-minute offsets ('+05:30', '+05:45', '-09:30'), daily and hourly, with maintenance exactly
--     at local midnight / local hour and one second before; the local date differs from the UTC date at -09:30
--   * the same maintenance from two other session zones on two identical tables gives the same partitions and
--     bounds; the session zone is restored, also when a table fails (unknown stored zone, logged, not raised)
--   * a named zone with DST (Europe/Berlin, 2026-03-29 and 2026-10-25): hourly tables across the gap and the
--     repeated hour (distinct names, strictly increasing bounds, no error rows), daily tables with 23 h and 25 h days
--   * retention cut computed in the zone of the table, one second either side of a local midnight
--   * an hourly epoch table is in UTC whatever the session zone, and has no stored time zone
-- The named-zone block needs the time zone tables, which the docker images do not have: without them
-- CONVERT_TZ to Europe/Berlin is NULL, the block runs in '+00:00' and its 28 assertions are reported as SKIP.
CALL tap.plan(63);
SET SESSION time_zone = '+00:00';
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

-- queries shared by several tables; #T# is the table name
SET @q_inc = 'SELECT COUNT(*) FROM information_schema.PARTITIONS a JOIN information_schema.PARTITIONS b
  ON b.TABLE_SCHEMA = a.TABLE_SCHEMA AND b.TABLE_NAME = a.TABLE_NAME AND b.PARTITION_ORDINAL_POSITION = a.PARTITION_ORDINAL_POSITION + 1
  WHERE a.TABLE_SCHEMA = ''t'' AND a.TABLE_NAME = ''#T#'' AND b.PARTITION_DESCRIPTION <> ''MAXVALUE''
    AND CAST(b.PARTITION_DESCRIPTION AS UNSIGNED) <= CAST(a.PARTITION_DESCRIPTION AS UNSIGNED)';
SET @q_distinct = 'SELECT COUNT(*) = COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''#T#''';
SET @q_ahead = 'SELECT MAX(CAST(PARTITION_DESCRIPTION AS UNSIGNED)) >= UNIX_TIMESTAMP() + 10800 FROM information_schema.PARTITIONS
  WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''#T#'' AND PARTITION_DESCRIPTION <> ''MAXVALUE''';
SET @q_len = 'SELECT CAST(hi.PARTITION_DESCRIPTION AS SIGNED) - CAST(lo.PARTITION_DESCRIPTION AS SIGNED)
  FROM information_schema.PARTITIONS hi JOIN information_schema.PARTITIONS lo
    ON lo.TABLE_SCHEMA = hi.TABLE_SCHEMA AND lo.TABLE_NAME = hi.TABLE_NAME
  WHERE hi.TABLE_SCHEMA = ''t'' AND hi.TABLE_NAME = ''#T#'' AND hi.PARTITION_NAME = ''#H#'' AND lo.PARTITION_NAME = ''#L#''';

-- ---- +05:30, daily: local midnight is 18:30 UTC ------------------------------------------------------
-- 2026-11-10 18:29:59 UTC is 2026-11-10 23:59:59 local, one second before the day changes
CALL tap.set_now('2026-11-10 18:29:59');
SET SESSION time_zone = '+05:30';
CREATE TABLE t.d530 (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.d530'', ''created_at'', ''time'', ''1 day'', 2)', '+05:30 daily: create_parent');
CALL tap.partitions_are('t', 'd530', 'p20261110,p20261111,p20261112,pmax', '+05:30 daily: the partition of now is the local day');
CALL tap.partition_bound_is('t', 'd530', 'p20261110', '1794335400', '+05:30 daily: first bound is local midnight (18:30 UTC)');
CALL tap.partition_bound_is('t', 'd530', 'p20261112', '1794508200', '+05:30 daily: last bound is local midnight too');
INSERT INTO t.d530 (created_at) VALUES ('2026-11-10 23:59:59'), ('2026-11-11 00:00:00');
CALL tap.partition_rows_is('t', 'd530', 'p20261110', 1, '+05:30 daily: local 23:59:59 stays in the day');
CALL tap.partition_rows_is('t', 'd530', 'p20261111', 1, '+05:30 daily: local midnight starts the next day');
SET SESSION time_zone = '+00:00';
CALL partman.run_maintenance_table('t.d530', NULL, FALSE);
CALL tap.partitions_are('t', 'd530', 'p20261110,p20261111,p20261112,pmax', '+05:30 daily: one second before local midnight nothing is added');
CALL tap.set_now('2026-11-10 18:30:00');
CALL partman.run_maintenance_table('t.d530', NULL, FALSE);
CALL tap.partitions_are('t', 'd530', 'p20261110,p20261111,p20261112,p20261113,pmax', '+05:30 daily: at local midnight one partition is added');
CALL tap.partition_bound_is('t', 'd530', 'p20261113', '1794594600', '+05:30 daily: its bound is local midnight');

-- ---- -09:30, daily: the local date is behind the UTC date --------------------------------------------
-- 2026-11-11 09:29:59 UTC is 2026-11-10 23:59:59 local
CALL tap.set_now('2026-11-11 09:29:59');
SET SESSION time_zone = '-09:30';
CREATE TABLE t.d930 (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.d930'', ''created_at'', ''time'', ''1 day'', 2)', '-09:30 daily: create_parent');
CALL tap.partitions_are('t', 'd930', 'p20261110,p20261111,p20261112,pmax', '-09:30 daily: named by the local date, not the UTC date');
CALL tap.partition_bound_is('t', 'd930', 'p20261110', '1794389400', '-09:30 daily: first bound is local midnight (09:30 UTC the next day)');

-- ---- +05:45, hourly: local hour boundaries are at :15 UTC -------------------------------------------
-- 2026-11-10 07:59:59 UTC is 13:44:59 local
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 07:59:59');
SET SESSION time_zone = '+05:45';
CREATE TABLE t.h545 (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.h545'', ''created_at'', ''time'', ''1 hour'', 2)', '+05:45 hourly: create_parent');
CALL tap.partitions_are('t', 'h545', 'p20261110_130000,p20261110_140000,p20261110_150000,pmax', '+05:45 hourly: the partition of now is the local hour');
CALL tap.partition_bound_is('t', 'h545', 'p20261110_130000', '1794298500', '+05:45 hourly: first bound is the next local hour (08:15 UTC)');
CALL tap.partition_bound_is('t', 'h545', 'p20261110_150000', '1794305700', '+05:45 hourly: last bound (10:15 UTC)');
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 08:14:59');
CALL partman.run_maintenance_table('t.h545', NULL, FALSE);
CALL tap.partitions_are('t', 'h545', 'p20261110_130000,p20261110_140000,p20261110_150000,pmax', '+05:45 hourly: one second before the local hour nothing is added');
CALL tap.set_now('2026-11-10 08:15:00');
CALL partman.run_maintenance_table('t.h545', NULL, FALSE);
CALL tap.partitions_are('t', 'h545', 'p20261110_130000,p20261110_140000,p20261110_150000,p20261110_160000,pmax', '+05:45 hourly: at the local hour one partition is added');
CALL tap.partition_bound_is('t', 'h545', 'p20261110_160000', '1794309300', '+05:45 hourly: its bound is the local hour (11:15 UTC)');

-- ---- the caller's session zone does not matter -------------------------------------------------------
-- two identical -03:00 tables, maintained at the same instant from a +09:00 and a -08:00 session
CALL tap.set_now('2026-11-10 12:00:00');
SET SESSION time_zone = '-03:00';
CREATE TABLE t.sa (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.sb (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.sa', 'created_at', 'time', '1 day', 2);
CALL partman.create_parent('t.sb', 'created_at', 'time', '1 day', 2);
-- 2026-11-13 03:00:00 UTC is 2026-11-13 00:00:00 in the zone of the tables
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-13 03:00:00');
SET SESSION time_zone = '+09:00';
CALL partman.run_maintenance_table('t.sa', NULL, FALSE);
CALL tap.query_is('SELECT @@SESSION.time_zone', '+09:00', 'session +09:00 restored after maintenance');
SET SESSION time_zone = '-08:00';
CALL partman.run_maintenance_table('t.sb', NULL, FALSE);
CALL tap.query_is('SELECT @@SESSION.time_zone', '-08:00', 'session -08:00 restored after maintenance');
CALL tap.partitions_are('t', 'sa', 'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,pmax', 'table maintained from +09:00: local days');
CALL tap.partitions_are('t', 'sb', 'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,pmax', 'table maintained from -08:00: the same partitions');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(PARTITION_NAME, ''='', PARTITION_DESCRIPTION ORDER BY PARTITION_ORDINAL_POSITION)
                             FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''sa'')
                        = (SELECT GROUP_CONCAT(PARTITION_NAME, ''='', PARTITION_DESCRIPTION ORDER BY PARTITION_ORDINAL_POSITION)
                             FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''sb'')',
                  '1', 'the two tables have the same names and bounds');
CALL tap.partition_bound_is('t', 'sb', 'p20261115', '1794798000', 'bounds are local midnights of -03:00 (03:00 UTC) whatever the session');

-- a failing table: the stored zone is unknown, the error is logged for the table and the session stays as it was
UPDATE partman.part_config SET time_zone = 'Nowhere/Nothing' WHERE table_schema = 't' AND table_name = 'sb';
SET SESSION time_zone = '+09:00';
CALL partman.run_maintenance_table('t.sb', NULL, FALSE);
CALL tap.log_count_is('t.sb', 'maintenance', 'error', 1, 'unknown stored zone: one error row for the table');
CALL tap.query_is('SELECT @@SESSION.time_zone', '+09:00', 'session +09:00 restored after the failing table');

-- ---- retention is cut in the zone of the table --------------------------------------------------------
-- +05:30 daily, retention 2 days, maintained from a UTC session. The partition of 11-12 ends at local midnight
-- 11-13 00:00 (= 11-12 18:30 UTC): it expires when the local clock reaches 11-15 00:00, not before.
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET SESSION time_zone = '+05:30';
CREATE TABLE t.rz (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.rz', 'created_at', 'time', '1 day', 2);
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 0 WHERE table_schema = 't' AND table_name = 'rz';
SET SESSION time_zone = '+00:00';
-- 2026-11-14 18:29:59 UTC = 2026-11-14 23:59:59 local: cut is 11-12 23:59:59 local, 11-10 and 11-11 expire
CALL tap.set_now('2026-11-14 18:29:59');
CALL partman.run_maintenance_table('t.rz', NULL, FALSE);
CALL tap.partitions_are('t', 'rz', 'p20261112,p20261113,p20261114,p20261115,p20261116,pmax', 'retention: one second before the local midnight the day ending then is kept');
-- 18:30:00 UTC = 2026-11-15 00:00:00 local: cut is 11-13 00:00:00 local
CALL tap.set_now('2026-11-14 18:30:00');
CALL partman.run_maintenance_table('t.rz', NULL, FALSE);
CALL tap.partitions_are('t', 'rz', 'p20261113,p20261114,p20261115,p20261116,p20261117,pmax', 'retention: at the local midnight the day that ended then expires');

-- ---- integer epoch tables stay in UTC ------------------------------------------------------------------
-- created from a +05:30 session at 18:29:59 UTC (local 23:59:59 the same day), maintained from -09:30
CALL tap.set_now('2026-11-10 18:29:59');
SET SESSION time_zone = '+05:30';
CREATE TABLE t.ep (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CALL tap.lives_ok('CALL partman.create_partition(''t.ep'', ''ts'', ''1 hour'', ''{"epoch": "seconds", "premake": 2}'')', 'epoch hourly: create_partition from a +05:30 session');
CALL tap.partitions_are('t', 'ep', 'p20261110_180000,p20261110_190000,p20261110_200000,pmax', 'epoch hourly: names are UTC hours');
CALL tap.partition_bound_is('t', 'ep', 'p20261110_200000', '1794344400', 'epoch hourly: last bound is 21:00 UTC');
CALL tap.query_is('SELECT time_zone IS NULL FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''ep''', '1', 'epoch table: no stored time zone');
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 19:00:00');
SET SESSION time_zone = '-09:30';
CALL partman.run_maintenance_table('t.ep', NULL, FALSE);
CALL tap.partitions_are('t', 'ep', 'p20261110_180000,p20261110_190000,p20261110_200000,p20261110_210000,pmax', 'epoch hourly: maintained from -09:30, the hour is the UTC hour');
CALL tap.query_is('SELECT @@SESSION.time_zone', '-09:30', 'epoch table: session zone untouched');

-- ---- named zone with DST: Europe/Berlin ----------------------------------------------------------------
-- 2026-03-29: 02:00 CET jumps to 03:00 CEST (01:00 UTC); 2026-10-25: 03:00 CEST falls back to 02:00 CET (01:00 UTC).
-- Without time zone tables the block runs in '+00:00' and its 28 assertions are SKIP results.
SET SESSION time_zone = '+00:00';
SET @tz_ok = (CONVERT_TZ('2026-01-01 00:00:00', '+00:00', 'Europe/Berlin') IS NOT NULL);
SET @z = IF(@tz_ok, 'Europe/Berlin', '+00:00');
SET @tap_skip_n = IF(@tz_ok, 0, 28), @tap_skip_reason = 'time zone tables not loaded';

-- daily across the spring change: 2026-03-26 12:00 CET is 11:00 UTC
CALL tap.set_now('2026-03-26 11:00:00');
CALL tap._exec(CONCAT('SET SESSION time_zone = ', QUOTE(@z)));
CREATE TABLE t.ds (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.ds'', ''created_at'', ''time'', ''1 day'', 5)', 'Berlin daily, spring: create_parent');
CALL tap.partitions_are('t', 'ds', 'p20260326,p20260327,p20260328,p20260329,p20260330,p20260331,pmax', 'Berlin daily, spring: one partition per local day');
CALL tap.partition_bound_is('t', 'ds', 'p20260329', '1774821600', 'Berlin daily, spring: the bound of 03-29 is local midnight in CEST (03-29 22:00 UTC)');
CALL tap.query_is(REPLACE(REPLACE(REPLACE(@q_len, '#T#', 'ds'), '#H#', 'p20260329'), '#L#', 'p20260328'), '82800', 'Berlin daily, spring: the day of the change is 23 hours long');
SET SESSION time_zone = '+00:00';
-- 2026-03-30 12:00 CEST is 10:00 UTC
CALL tap.set_now('2026-03-30 10:00:00');
CALL partman.run_maintenance_table('t.ds', NULL, FALSE);
CALL tap.partitions_are('t', 'ds', 'p20260326,p20260327,p20260328,p20260329,p20260330,p20260331,p20260401,p20260402,p20260403,p20260404,pmax', 'Berlin daily, spring: maintenance after the change keeps one partition per day');

-- daily across the autumn change: 2026-10-22 12:00 CEST is 10:00 UTC
CALL tap.set_now('2026-10-22 10:00:00');
CALL tap._exec(CONCAT('SET SESSION time_zone = ', QUOTE(@z)));
CREATE TABLE t.df (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.df'', ''created_at'', ''time'', ''1 day'', 5)', 'Berlin daily, autumn: create_parent');
CALL tap.partitions_are('t', 'df', 'p20261022,p20261023,p20261024,p20261025,p20261026,p20261027,pmax', 'Berlin daily, autumn: one partition per local day');
CALL tap.partition_bound_is('t', 'df', 'p20261025', '1792969200', 'Berlin daily, autumn: the bound of 10-25 is local midnight in CET (10-25 23:00 UTC)');
CALL tap.query_is(REPLACE(REPLACE(REPLACE(@q_len, '#T#', 'df'), '#H#', 'p20261025'), '#L#', 'p20261024'), '90000', 'Berlin daily, autumn: the day of the change is 25 hours long');
SET SESSION time_zone = '+00:00';
-- 2026-10-26 12:00 CET is 11:00 UTC
CALL tap.set_now('2026-10-26 11:00:00');
CALL partman.run_maintenance_table('t.df', NULL, FALSE);
CALL tap.partitions_are('t', 'df', 'p20261022,p20261023,p20261024,p20261025,p20261026,p20261027,p20261028,p20261029,p20261030,p20261031,pmax', 'Berlin daily, autumn: maintenance after the change keeps one partition per day');

-- hourly across the gap: created 2026-03-29 00:30 CET (2026-03-28 23:30 UTC), maintained hourly from a UTC session
CALL tap.set_now('2026-03-28 23:30:00');
CALL tap._exec(CONCAT('SET SESSION time_zone = ', QUOTE(@z)));
CREATE TABLE t.hs (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.hs'', ''created_at'', ''time'', ''1 hour'', 4)', 'Berlin hourly, gap: create_parent');
CALL tap.query_is('SELECT time_zone FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''hs''', @z, 'Berlin hourly, gap: zone stored');
-- Local 00:30 floors to 00:00; premake 4 gives steps 00:00 to 04:00 (target 05:00). The step 02:00 to 03:00 is
-- zero-width (both ends are the instant of 03:00 CEST), so it gets no partition.
CALL tap.partitions_are('t', 'hs', 'p20260329_000000,p20260329_010000,p20260329_030000,p20260329_040000,pmax', 'Berlin hourly, gap: no partition for the skipped hour');
CALL tap.hasnt_partition('t', 'hs', 'p20260329_020000', 'Berlin hourly, gap: the skipped hour has no partition');
-- 2026-03-29 01:00:00 UTC: 20454 days from 1970 to 2026-01-01 (56 * 365 + 14 leap days), + 87 days to 03-29
-- = 20541 days * 86400 = 1774742400, + 3600 = 1774746000. It is also the instant of 03:00 CEST.
CALL tap.partition_bound_is('t', 'hs', 'p20260329_010000', '1774746000', 'Berlin hourly, gap: the partition before the gap ends at 03:00 CEST (01:00 UTC)');
-- the session zone is Europe/Berlin here: 01:59:59 is the last second before the gap, 03:00:00 the first after it
INSERT INTO t.hs (created_at) VALUES ('2026-03-29 01:59:59'), ('2026-03-29 03:00:00');
CALL tap.partition_rows_is('t', 'hs', 'p20260329_010000', 1, 'Berlin hourly, gap: 01:59:59 stays before the gap');
CALL tap.partition_rows_is('t', 'hs', 'p20260329_030000', 1, 'Berlin hourly, gap: 03:00:00 goes to the partition named after it');
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-03-29 00:30:00');
CALL partman.run_maintenance_table('t.hs', NULL, FALSE);
CALL tap.set_now('2026-03-29 01:30:00');
CALL partman.run_maintenance_table('t.hs', NULL, FALSE);
CALL tap.set_now('2026-03-29 02:30:00');
CALL partman.run_maintenance_table('t.hs', NULL, FALSE);
CALL tap.set_now('2026-03-29 03:30:00');
CALL partman.run_maintenance_table('t.hs', NULL, FALSE);
CALL tap.log_count_is('t.hs', NULL, 'error', 0, 'Berlin hourly, gap: no error rows');
CALL tap.query_is(REPLACE(@q_inc, '#T#', 'hs'), '0', 'Berlin hourly, gap: bounds strictly increasing');
CALL tap.query_is(REPLACE(@q_distinct, '#T#', 'hs'), '1', 'Berlin hourly, gap: no duplicate partition names');
CALL tap.query_is(REPLACE(@q_ahead, '#T#', 'hs'), '1', 'Berlin hourly, gap: premake still reaches hours ahead');

-- hourly across the repeated hour: created 2026-10-25 01:30 CEST (2026-10-24 23:30 UTC)
CALL tap.set_now('2026-10-24 23:30:00');
CALL tap._exec(CONCAT('SET SESSION time_zone = ', QUOTE(@z)));
CREATE TABLE t.hf (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.hf'', ''created_at'', ''time'', ''1 hour'', 4)', 'Berlin hourly, repeated hour: create_parent');
CALL tap.query_is('SELECT time_zone FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''hf''', @z, 'Berlin hourly, repeated hour: zone stored');
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-10-25 00:30:00');
CALL partman.run_maintenance_table('t.hf', NULL, FALSE);
CALL tap.set_now('2026-10-25 01:30:00');
CALL partman.run_maintenance_table('t.hf', NULL, FALSE);
CALL tap.set_now('2026-10-25 02:30:00');
CALL partman.run_maintenance_table('t.hf', NULL, FALSE);
CALL tap.set_now('2026-10-25 03:30:00');
CALL partman.run_maintenance_table('t.hf', NULL, FALSE);
CALL tap.log_count_is('t.hf', NULL, 'error', 0, 'Berlin hourly, repeated hour: no error rows');
CALL tap.query_is(REPLACE(@q_inc, '#T#', 'hf'), '0', 'Berlin hourly, repeated hour: bounds strictly increasing');
CALL tap.query_is(REPLACE(@q_distinct, '#T#', 'hf'), '1', 'Berlin hourly, repeated hour: no duplicate partition names');
CALL tap.query_is(REPLACE(@q_ahead, '#T#', 'hf'), '1', 'Berlin hourly, repeated hour: premake still reaches hours ahead');
CALL tap.query_is('SELECT @@SESSION.time_zone', '+00:00', 'Berlin tables: session zone restored after every run');
SET @tap_skip_n = 0;

SET SESSION time_zone = SYSTEM;
CALL tap.finish();
