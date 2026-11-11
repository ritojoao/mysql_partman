-- TIMESTAMP tables in named time zones across the autumn clock change, when one local hour happens twice.
-- Bounds are UNIX_TIMESTAMP('<local wall clock>') in the stored zone, steps are local wall-clock steps.
-- Needs named time zones (mysql_tzinfo_to_sql): without them every assertion is reported as "# SKIP".
-- (The spring-forward hour that does not exist is not covered here.)
--
-- How the repeated hour behaves (Europe/Berlin, 2026-10-25, 03:00 CEST -> 02:00 CET at 01:00 UTC):
--   local 02:00..02:59 exists twice, first at 00:00..00:59 UTC (CEST), then at 01:00..01:59 UTC (CET).
--   UNIX_TIMESTAMP of a repeated local time answers with its FIRST instant (the summer time one), so the bound
--   '2026-10-25 02:00:00' is 00:00 UTC and the bound '2026-10-25 03:00:00' (not repeated) is 02:00 UTC.
--   The partition named p20261025_020000 therefore covers two real hours. FROM_UNIXTIME of a bound is never
--   ambiguous in a harmful way, because only first instants are ever written as bounds.
--
-- Reference instants (UTC epoch, derived by hand):
--   2026-11-11 00:00:00 UTC = 1794355200 (test-timestamp.sql), 17 days earlier:
--   E = 2026-10-25 00:00:00 UTC = 1794355200 - 17 * 86400 = 1794355200 - 1468800 = 1792886400
--   Berlin before the change is UTC+2, after it UTC+1. Local clock 02:00 (first) = E, 03:00 = E + 7200 (CET),
--   and from then on local h:00 = E + (h - 1) * 3600 for h >= 3; before: local h:00 = E + (h - 2) * 3600.
--   2026-04-04 00:00:00 UTC = 1794355200 - 221 * 86400 = 1794355200 - 19094400 = 1775260800
--   (Apr 4 -> Nov 4 is 214 days, plus 7 to Nov 11 = 221).
--   Sydney (AEDT UTC+11 -> AEST UTC+10): the rule is the first Sunday of April at 03:00 local daylight time.
--   April 1 2026 is a Wednesday (Jan 1 2026 is a Thursday, Apr 1 is day 91, 90 mod 7 = 6 days later), so the first
--   Sunday is April 5. 03:00 AEDT is 16:00 UTC on April 4. Local 02:00 (first, AEDT) = 15:00 UTC April 4:
--   F = 1775260800 + 15 * 3600 = 1775260800 + 54000 = 1775314800. Same shape as Berlin with E replaced by F.
--   Lord Howe (UTC+11 summer, UTC+10:30 standard, 30 minute saving): ends the first Sunday of April, also April 5,
--   at 02:00 local daylight time (15:00 UTC April 4), clocks go back to 01:30. The repeated time is 01:30..01:59,
--   so local midnights are never ambiguous.
CALL tap.plan(79);
SET SESSION time_zone = '+00:00';
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

SET @tz_ok = (CONVERT_TZ('2026-01-01 00:00:00', 'UTC', 'Europe/Berlin') IS NOT NULL
          AND CONVERT_TZ('2026-01-01 00:00:00', 'UTC', 'Australia/Sydney') IS NOT NULL
          AND CONVERT_TZ('2026-01-01 00:00:00', 'UTC', 'Australia/Lord_Howe') IS NOT NULL);

DROP PROCEDURE IF EXISTS t.tz_dst_autumn_body;
DELIMITER $$
CREATE PROCEDURE t.tz_dst_autumn_body()
body: BEGIN
  DECLARE v_i INT DEFAULT 0;

  IF NOT COALESCE(@tz_ok, 0) THEN
    WHILE v_i < 79 DO
      CALL tap.skip(CONCAT('time zone assertion ', v_i + 1), 'no named time zones (time zone tables not loaded)');
      SET v_i = v_i + 1;
    END WHILE;
    LEAVE body;
  END IF;

  -- queries shared by the cases; %T is the table name
  SET @q_incr = 'SELECT COUNT(*) FROM (SELECT CAST(PARTITION_DESCRIPTION AS SIGNED) AS b, LAG(CAST(PARTITION_DESCRIPTION AS SIGNED)) OVER (ORDER BY PARTITION_ORDINAL_POSITION) AS prev_b FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''%T'' AND PARTITION_NAME IS NOT NULL AND PARTITION_DESCRIPTION <> ''MAXVALUE'') AS s WHERE b <= prev_b';
  SET @q_dups = 'SELECT COUNT(*) - COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''%T'' AND PARTITION_NAME IS NOT NULL';
  SET @q_bounds = 'SELECT GROUP_CONCAT(PARTITION_DESCRIPTION ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR '','') FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''%T'' AND PARTITION_NAME IS NOT NULL';
  SET @q_ahead = 'SELECT CAST(MAX(CAST(PARTITION_DESCRIPTION AS SIGNED)) AS SIGNED) - CAST(UNIX_TIMESTAMP() AS SIGNED) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''%T'' AND PARTITION_NAME IS NOT NULL AND PARTITION_DESCRIPTION <> ''MAXVALUE''';
  SET @q_width = 'SELECT CAST(MAX(IF(PARTITION_NAME = ''%U'', PARTITION_DESCRIPTION, NULL)) AS SIGNED) - CAST(MAX(IF(PARTITION_NAME = ''%L'', PARTITION_DESCRIPTION, NULL)) AS SIGNED) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''%T''';
  SET @q_distinct = 'SELECT COUNT(DISTINCT UNIX_TIMESTAMP(created_at)) FROM t.%T';

  -- ======== a. Europe/Berlin, 1 hour, 2026-10-25 ====================================================
  -- Instants (UTC) and the local time of the table: E = 1792886400.
  --   create  2026-10-24 21:30 = E - 9000  local 23:30 CEST Oct 24
  --   M1      2026-10-24 22:30 = E - 5400  local 00:30 CEST
  --   M2      2026-10-24 23:30 = E - 1800  local 01:30 CEST
  --   M3      2026-10-25 00:30 = E + 1800  local 02:30 CEST (first 02:30)
  --   M4      2026-10-25 01:30 = E + 5400  local 02:30 CET  (second 02:30)
  --   M5      2026-10-25 02:30 = E + 9000  local 03:30 CET
  --   M6      2026-10-25 03:30 = E + 12600 local 04:30 CET
  -- premake 2: the target is floor(local now) + 3 hours, local arithmetic. Create: floor 23:00, target 02:00,
  -- so lower bounds 23:00, 00:00, 01:00 with upper bounds 00:00 = E - 7200, 01:00 = E - 3600, 02:00 = E.
  -- M1: floor 00:00, target 03:00, last bound E is local 02:00: add p..02 with upper 03:00 = E + 7200.
  -- M2: floor 01:00, target 04:00, last 03:00: add p..03, upper 04:00 = E + 10800.
  -- M3: floor 02:00, target 05:00, last 04:00: add p..04, upper 05:00 = E + 14400.
  -- M4: floor 02:00 (same local clock), target 05:00, last 05:00: nothing to add.
  -- M5: floor 03:00, target 06:00: add p..05, upper 06:00 = E + 18000.
  -- M6: floor 04:00, target 07:00: add p..06, upper 07:00 = E + 21600.
  CREATE TABLE t.xa (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
  CALL tap.set_now('2026-10-24 21:30:00');
  SET SESSION time_zone = 'Europe/Berlin';
  CALL tap.lives_ok('CALL partman.create_parent(''t.xa'', ''created_at'', ''time'', ''1 hour'', 2)', 'Berlin 1 hour: create_parent');
  SET SESSION time_zone = '+00:00';
  CALL tap.query_is('SELECT time_zone FROM partman.part_config WHERE table_name = ''xa''', 'Europe/Berlin', 'Berlin 1 hour: the zone name is stored');
  CALL tap.partitions_are('t', 'xa', 'p20261024_230000,p20261025_000000,p20261025_010000,pmax', 'Berlin 1 hour: first layout');

  CALL tap.set_now('2026-10-24 22:30:00');
  CALL partman.run_maintenance_table('t.xa', NULL, FALSE);
  CALL tap.partitions_are('t', 'xa', 'p20261024_230000,p20261025_000000,p20261025_010000,p20261025_020000,pmax', 'Berlin 1 hour: 00:30 CEST adds 02:00');
  CALL tap.set_now('2026-10-24 23:30:00');
  CALL partman.run_maintenance_table('t.xa', NULL, FALSE);
  CALL tap.partitions_are('t', 'xa', 'p20261024_230000,p20261025_000000,p20261025_010000,p20261025_020000,p20261025_030000,pmax', 'Berlin 1 hour: 01:30 CEST adds 03:00');
  CALL tap.set_now('2026-10-25 00:30:00');
  CALL partman.run_maintenance_table('t.xa', NULL, FALSE);
  CALL tap.partitions_are('t', 'xa', 'p20261024_230000,p20261025_000000,p20261025_010000,p20261025_020000,p20261025_030000,p20261025_040000,pmax', 'Berlin 1 hour: first 02:30 adds 04:00');
  -- last bound E + 14400 minus now E + 1800
  CALL tap.query_is(REPLACE(@q_ahead, '%T', 'xa'), '12600', 'Berlin 1 hour: premake ahead at the first 02:30');
  CALL tap.set_now('2026-10-25 01:30:00');
  CALL partman.run_maintenance_table('t.xa', NULL, FALSE);
  CALL tap.partitions_are('t', 'xa', 'p20261024_230000,p20261025_000000,p20261025_010000,p20261025_020000,p20261025_030000,p20261025_040000,pmax', 'Berlin 1 hour: second 02:30 adds nothing, no duplicate');
  -- last bound E + 14400 minus now E + 5400
  CALL tap.query_is(REPLACE(@q_ahead, '%T', 'xa'), '9000', 'Berlin 1 hour: premake ahead at the second 02:30');
  CALL tap.set_now('2026-10-25 02:30:00');
  CALL partman.run_maintenance_table('t.xa', NULL, FALSE);
  CALL tap.partitions_are('t', 'xa', 'p20261024_230000,p20261025_000000,p20261025_010000,p20261025_020000,p20261025_030000,p20261025_040000,p20261025_050000,pmax', 'Berlin 1 hour: 03:30 CET adds 05:00');
  CALL tap.set_now('2026-10-25 03:30:00');
  CALL partman.run_maintenance_table('t.xa', NULL, FALSE);
  CALL tap.partitions_are('t', 'xa', 'p20261024_230000,p20261025_000000,p20261025_010000,p20261025_020000,p20261025_030000,p20261025_040000,p20261025_050000,p20261025_060000,pmax', 'Berlin 1 hour: exact final partition list');
  -- last bound E + 21600 minus now E + 12600
  CALL tap.query_is(REPLACE(@q_ahead, '%T', 'xa'), '9000', 'Berlin 1 hour: premake ahead at the end');
  -- bounds: E-7200, E-3600, E, E+7200, E+10800, E+14400, E+18000, E+21600
  CALL tap.query_is(REPLACE(@q_bounds, '%T', 'xa'),
                    '1792879200,1792882800,1792886400,1792893600,1792897200,1792900800,1792904400,1792908000,MAXVALUE',
                    'Berlin 1 hour: exact epoch bounds');
  CALL tap.query_is(REPLACE(@q_dups, '%T', 'xa'), '0', 'Berlin 1 hour: no duplicate partition names');
  CALL tap.query_is(REPLACE(@q_incr, '%T', 'xa'), '0', 'Berlin 1 hour: bounds strictly increasing');
  CALL tap.partition_bound_is('t', 'xa', 'p20261025_010000', '1792886400', 'Berlin 1 hour: bound before the repeated hour is E (02:00 CEST)');
  CALL tap.partition_bound_is('t', 'xa', 'p20261025_020000', '1792893600', 'Berlin 1 hour: the repeated hour ends at E + 7200 (03:00 CET)');
  CALL tap.query_is(REPLACE(REPLACE(REPLACE(@q_width, '%T', 'xa'), '%U', 'p20261025_020000'), '%L', 'p20261025_010000'),
                    '7200', 'Berlin 1 hour: the repeated hour is two real hours wide');
  -- both 02:30: E + 1800 (CEST) and E + 5400 (CET); both are in [E, E + 7200)
  INSERT INTO t.xa (created_at) VALUES (FROM_UNIXTIME(1792888200)), (FROM_UNIXTIME(1792891800));
  CALL tap.query_is(REPLACE(@q_distinct, '%T', 'xa'), '2', 'Berlin 1 hour: the two 02:30 are two distinct instants');
  CALL tap.partition_rows_is('t', 'xa', 'p20261025_020000', 2, 'Berlin 1 hour: both 02:30 land in the same partition');

  -- ======== b. Europe/Berlin, 30 minute, 2026-10-25 ==================================================
  -- Names p<date>_<HHMM>00. A bound inside the repeated hour is its first instant, so
  --   p..020000 = [02:00, 02:30) = [E, E + 1800)            one real half hour
  --   p..023000 = [02:30, 03:00) = [E + 1800, E + 7200)     90 real minutes (02:30..02:59 CEST, then 02:00..02:59 CET)
  -- Instants (UTC): create 2026-10-24 23:10 = E - 3000 (local 01:10 CEST), N1 23:40 = E - 1200 (01:40),
  --   N2 2026-10-25 00:40 = E + 2400 (02:40 CEST), N3 01:40 = E + 6000 (02:40 CET), N4 02:40 = E + 9600 (03:40 CET),
  --   N5 03:40 = E + 13200 (04:40 CET).
  -- premake 2: target = floor(local now to 30 min) + 90 minutes.
  -- Create: floor 01:00, target 02:30: lower 01:00, 01:30, 02:00; uppers 01:30 = E - 1800, 02:00 = E, 02:30 = E + 1800.
  -- N1: floor 01:30, target 03:00, last E + 1800 is local 02:30: add p..023000, upper 03:00 = E + 7200.
  -- N2: floor 02:30, target 04:00, last 03:00: add 03:00 (upper 03:30 = E + 9000), 03:30 (upper 04:00 = E + 10800).
  -- N3: floor 02:30, target 04:00, last 04:00: nothing.
  -- N4: floor 03:30, target 05:00: add 04:00 (E + 12600), 04:30 (E + 14400).
  -- N5: floor 04:30, target 06:00: add 05:00 (E + 16200), 05:30 (E + 18000).
  CREATE TABLE t.xb (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
  CALL tap.set_now('2026-10-24 23:10:00');
  SET SESSION time_zone = 'Europe/Berlin';
  CALL tap.lives_ok('CALL partman.create_parent(''t.xb'', ''created_at'', ''time'', ''30 minute'', 2)', 'Berlin 30 minute: create_parent');
  SET SESSION time_zone = '+00:00';
  CALL tap.partitions_are('t', 'xb', 'p20261025_010000,p20261025_013000,p20261025_020000,pmax', 'Berlin 30 minute: first layout');
  CALL tap.set_now('2026-10-24 23:40:00');
  CALL partman.run_maintenance_table('t.xb', NULL, FALSE);
  CALL tap.partitions_are('t', 'xb', 'p20261025_010000,p20261025_013000,p20261025_020000,p20261025_023000,pmax', 'Berlin 30 minute: 01:40 CEST adds 02:30');
  CALL tap.set_now('2026-10-25 00:40:00');
  CALL partman.run_maintenance_table('t.xb', NULL, FALSE);
  CALL tap.partitions_are('t', 'xb', 'p20261025_010000,p20261025_013000,p20261025_020000,p20261025_023000,p20261025_030000,p20261025_033000,pmax', 'Berlin 30 minute: first 02:40 adds 03:00 and 03:30');
  CALL tap.set_now('2026-10-25 01:40:00');
  CALL partman.run_maintenance_table('t.xb', NULL, FALSE);
  CALL tap.partitions_are('t', 'xb', 'p20261025_010000,p20261025_013000,p20261025_020000,p20261025_023000,p20261025_030000,p20261025_033000,pmax', 'Berlin 30 minute: second 02:40 adds nothing');
  -- last bound E + 10800 minus now E + 6000
  CALL tap.query_is(REPLACE(@q_ahead, '%T', 'xb'), '4800', 'Berlin 30 minute: premake ahead at the second 02:40');
  CALL tap.set_now('2026-10-25 02:40:00');
  CALL partman.run_maintenance_table('t.xb', NULL, FALSE);
  CALL tap.partitions_are('t', 'xb', 'p20261025_010000,p20261025_013000,p20261025_020000,p20261025_023000,p20261025_030000,p20261025_033000,p20261025_040000,p20261025_043000,pmax', 'Berlin 30 minute: 03:40 CET adds 04:00 and 04:30');
  CALL tap.set_now('2026-10-25 03:40:00');
  CALL partman.run_maintenance_table('t.xb', NULL, FALSE);
  CALL tap.partitions_are('t', 'xb', 'p20261025_010000,p20261025_013000,p20261025_020000,p20261025_023000,p20261025_030000,p20261025_033000,p20261025_040000,p20261025_043000,p20261025_050000,p20261025_053000,pmax', 'Berlin 30 minute: exact final partition list');
  -- last bound E + 18000 minus now E + 13200
  CALL tap.query_is(REPLACE(@q_ahead, '%T', 'xb'), '4800', 'Berlin 30 minute: premake ahead at the end');
  -- E-1800, E, E+1800, E+7200, E+9000, E+10800, E+12600, E+14400, E+16200, E+18000
  CALL tap.query_is(REPLACE(@q_bounds, '%T', 'xb'),
                    '1792884600,1792886400,1792888200,1792893600,1792895400,1792897200,1792899000,1792900800,1792902600,1792904400,MAXVALUE',
                    'Berlin 30 minute: exact epoch bounds');
  CALL tap.query_is(REPLACE(@q_dups, '%T', 'xb'), '0', 'Berlin 30 minute: no duplicate partition names');
  CALL tap.query_is(REPLACE(@q_incr, '%T', 'xb'), '0', 'Berlin 30 minute: bounds strictly increasing');
  CALL tap.partition_bound_is('t', 'xb', 'p20261025_020000', '1792888200', 'Berlin 30 minute: 02:00 partition ends at E + 1800 (02:30 CEST)');
  CALL tap.partition_bound_is('t', 'xb', 'p20261025_023000', '1792893600', 'Berlin 30 minute: 02:30 partition ends at E + 7200 (03:00 CET)');
  CALL tap.query_is(REPLACE(REPLACE(REPLACE(@q_width, '%T', 'xb'), '%U', 'p20261025_023000'), '%L', 'p20261025_020000'),
                    '5400', 'Berlin 30 minute: the 02:30 partition is 90 real minutes wide');
  -- both 02:30 instants: E + 1800 (on the bound, so in the next partition) and E + 5400
  INSERT INTO t.xb (created_at) VALUES (FROM_UNIXTIME(1792888200)), (FROM_UNIXTIME(1792891800));
  CALL tap.query_is(REPLACE(@q_distinct, '%T', 'xb'), '2', 'Berlin 30 minute: the two 02:30 are two distinct instants');
  CALL tap.partition_rows_is('t', 'xb', 'p20261025_023000', 2, 'Berlin 30 minute: both 02:30 land in the same partition');

  -- ======== c. Australia/Sydney, 1 hour, 2026-04-05 ==================================================
  -- Same shape as case a with F = 1775314800 (02:00 AEDT = 15:00 UTC April 4) in place of E.
  -- Instants (UTC): create 2026-04-04 12:30 = F - 9000 (local 23:30 AEDT), M1 13:30 (00:30), M2 14:30 (01:30),
  --   M3 15:30 = F + 1800 (02:30 AEDT), M4 16:30 = F + 5400 (02:30 AEST), M5 17:30 (03:30), M6 18:30 = F + 12600 (04:30).
  -- Bounds: F - 7200 = 1775307600, F - 3600 = 1775311200, F = 1775314800, F + 7200 = 1775322000,
  --   F + 10800 = 1775325600, F + 14400 = 1775329200, F + 18000 = 1775332800, F + 21600 = 1775336400.
  CREATE TABLE t.xc (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
  CALL tap.set_now('2026-04-04 12:30:00');
  SET SESSION time_zone = 'Australia/Sydney';
  CALL tap.lives_ok('CALL partman.create_parent(''t.xc'', ''created_at'', ''time'', ''1 hour'', 2)', 'Sydney 1 hour: create_parent');
  SET SESSION time_zone = '+00:00';
  CALL tap.query_is('SELECT time_zone FROM partman.part_config WHERE table_name = ''xc''', 'Australia/Sydney', 'Sydney 1 hour: the zone name is stored');
  CALL tap.partitions_are('t', 'xc', 'p20260404_230000,p20260405_000000,p20260405_010000,pmax', 'Sydney 1 hour: first layout');
  CALL tap.set_now('2026-04-04 13:30:00');
  CALL partman.run_maintenance_table('t.xc', NULL, FALSE);
  CALL tap.set_now('2026-04-04 14:30:00');
  CALL partman.run_maintenance_table('t.xc', NULL, FALSE);
  CALL tap.set_now('2026-04-04 15:30:00');
  CALL partman.run_maintenance_table('t.xc', NULL, FALSE);
  CALL tap.partitions_are('t', 'xc', 'p20260404_230000,p20260405_000000,p20260405_010000,p20260405_020000,p20260405_030000,p20260405_040000,pmax', 'Sydney 1 hour: first 02:30 (AEDT)');
  CALL tap.set_now('2026-04-04 16:30:00');
  CALL partman.run_maintenance_table('t.xc', NULL, FALSE);
  CALL tap.partitions_are('t', 'xc', 'p20260404_230000,p20260405_000000,p20260405_010000,p20260405_020000,p20260405_030000,p20260405_040000,pmax', 'Sydney 1 hour: second 02:30 (AEST) adds nothing');
  CALL tap.set_now('2026-04-04 17:30:00');
  CALL partman.run_maintenance_table('t.xc', NULL, FALSE);
  CALL tap.set_now('2026-04-04 18:30:00');
  CALL partman.run_maintenance_table('t.xc', NULL, FALSE);
  CALL tap.partitions_are('t', 'xc', 'p20260404_230000,p20260405_000000,p20260405_010000,p20260405_020000,p20260405_030000,p20260405_040000,p20260405_050000,p20260405_060000,pmax', 'Sydney 1 hour: exact final partition list');
  CALL tap.query_is(REPLACE(@q_bounds, '%T', 'xc'),
                    '1775307600,1775311200,1775314800,1775322000,1775325600,1775329200,1775332800,1775336400,MAXVALUE',
                    'Sydney 1 hour: exact epoch bounds');
  CALL tap.query_is(REPLACE(@q_dups, '%T', 'xc'), '0', 'Sydney 1 hour: no duplicate partition names');
  CALL tap.query_is(REPLACE(@q_incr, '%T', 'xc'), '0', 'Sydney 1 hour: bounds strictly increasing');
  CALL tap.partition_bound_is('t', 'xc', 'p20260405_010000', '1775314800', 'Sydney 1 hour: bound before the repeated hour is F');
  CALL tap.partition_bound_is('t', 'xc', 'p20260405_020000', '1775322000', 'Sydney 1 hour: the repeated hour ends at F + 7200');
  CALL tap.query_is(REPLACE(REPLACE(REPLACE(@q_width, '%T', 'xc'), '%U', 'p20260405_020000'), '%L', 'p20260405_010000'),
                    '7200', 'Sydney 1 hour: the repeated hour is two real hours wide');
  -- F + 1800 (AEDT) and F + 5400 (AEST)
  INSERT INTO t.xc (created_at) VALUES (FROM_UNIXTIME(1775316600)), (FROM_UNIXTIME(1775320200));
  CALL tap.query_is(REPLACE(@q_distinct, '%T', 'xc'), '2', 'Sydney 1 hour: the two 02:30 are two distinct instants');
  CALL tap.partition_rows_is('t', 'xc', 'p20260405_020000', 2, 'Sydney 1 hour: both 02:30 land in the same partition');

  -- ======== d. Australia/Lord_Howe, 1 day, 2026-04-05 ================================================
  -- Midnights: Apr 5 00:00 LHDT (UTC+11)   = Apr 4 13:00 UTC = 1775260800 + 46800 = 1775307600
  --            Apr 6 00:00 LHST (UTC+10:30) = Apr 5 13:30 UTC = 1775347200 + 48600 = 1775395800
  --            Apr 7 00:00 LHST             = Apr 6 13:30 UTC = 1775433600 + 48600 = 1775482200
  --            Apr 8 00:00 = 1775482200 + 86400 = 1775568600, Apr 9 00:00 = 1775655000
  -- The day of Apr 5 is 1775395800 - 1775307600 = 88200 s (24.5 h).
  -- create 2026-04-04 01:00 UTC (local noon Apr 4): floor Apr 4, target Apr 7: lower Apr 4, 5, 6.
  -- I1 2026-04-04 14:30 UTC = local 01:30 Apr 5 (LHDT): floor Apr 5, target Apr 8, last Apr 7: add p20260407.
  -- I2 2026-04-04 15:30 UTC = local 02:00 Apr 5 (LHST, after the change): same day, nothing to add.
  -- I3 2026-04-05 14:00 UTC = local 00:30 Apr 6: floor Apr 6, target Apr 9, last Apr 8: add p20260408.
  CREATE TABLE t.xd (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
  CALL tap.set_now('2026-04-04 01:00:00');
  SET SESSION time_zone = 'Australia/Lord_Howe';
  CALL tap.lives_ok('CALL partman.create_parent(''t.xd'', ''created_at'', ''time'', ''1 day'', 2)', 'Lord Howe 1 day: create_parent');
  SET SESSION time_zone = '+00:00';
  CALL tap.partitions_are('t', 'xd', 'p20260404,p20260405,p20260406,pmax', 'Lord Howe 1 day: first layout');
  CALL tap.partition_bound_is('t', 'xd', 'p20260404', '1775307600', 'Lord Howe 1 day: the day before ends at the local midnight of Apr 5 (UTC+11)');
  CALL tap.partition_bound_is('t', 'xd', 'p20260405', '1775395800', 'Lord Howe 1 day: the day of the change ends at the local midnight of Apr 6 (UTC+10:30)');
  CALL tap.partition_bound_is('t', 'xd', 'p20260406', '1775482200', 'Lord Howe 1 day: the day after ends at the local midnight of Apr 7');
  CALL tap.query_is(REPLACE(REPLACE(REPLACE(@q_width, '%T', 'xd'), '%U', 'p20260405'), '%L', 'p20260404'),
                    '88200', 'Lord Howe 1 day: the day of the change is 24.5 hours wide');
  CALL tap.set_now('2026-04-04 14:30:00');
  CALL partman.run_maintenance_table('t.xd', NULL, FALSE);
  CALL tap.partitions_are('t', 'xd', 'p20260404,p20260405,p20260406,p20260407,pmax', 'Lord Howe 1 day: before the change adds Apr 7');
  CALL tap.set_now('2026-04-04 15:30:00');
  CALL partman.run_maintenance_table('t.xd', NULL, FALSE);
  CALL tap.set_now('2026-04-05 14:00:00');
  CALL partman.run_maintenance_table('t.xd', NULL, FALSE);
  CALL tap.partitions_are('t', 'xd', 'p20260404,p20260405,p20260406,p20260407,p20260408,pmax', 'Lord Howe 1 day: exact final partition list');
  CALL tap.partition_bound_is('t', 'xd', 'p20260407', '1775568600', 'Lord Howe 1 day: Apr 7 ends at the local midnight of Apr 8');
  CALL tap.partition_bound_is('t', 'xd', 'p20260408', '1775655000', 'Lord Howe 1 day: Apr 8 ends at the local midnight of Apr 9');
  CALL tap.query_is(REPLACE(@q_incr, '%T', 'xd'), '0', 'Lord Howe 1 day: bounds strictly increasing');
  CALL tap.query_is('SELECT GROUP_CONCAT(CONVERT_TZ(FROM_UNIXTIME(CAST(PARTITION_DESCRIPTION AS SIGNED)), ''+00:00'', ''Australia/Lord_Howe'') ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR '','') FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''xd'' AND PARTITION_NAME IN (''p20260404'', ''p20260405'', ''p20260406'')',
                    '2026-04-05 00:00:00,2026-04-06 00:00:00,2026-04-07 00:00:00', 'Lord Howe 1 day: the bounds are local midnights');
  -- one second before and on each bound: 1775307599 and 1775307600, 1775395799 and 1775395800
  INSERT INTO t.xd (created_at) VALUES (FROM_UNIXTIME(1775307599)), (FROM_UNIXTIME(1775307600)),
                                       (FROM_UNIXTIME(1775395799)), (FROM_UNIXTIME(1775395800));
  CALL tap.partition_rows_is('t', 'xd', 'p20260404', 1, 'Lord Howe 1 day: last second of Apr 4');
  CALL tap.partition_rows_is('t', 'xd', 'p20260405', 2, 'Lord Howe 1 day: the whole 24.5 hour day of Apr 5');
  CALL tap.partition_rows_is('t', 'xd', 'p20260406', 1, 'Lord Howe 1 day: first second of Apr 6');

  -- ======== e. Europe/Berlin, 1 day, 2026-10-25 ======================================================
  -- Midnights: Oct 24 00:00 CEST = Oct 23 22:00 UTC = E - 93600 = 1792792800
  --            Oct 25 00:00 CEST = Oct 24 22:00 UTC = E - 7200  = 1792879200
  --            Oct 26 00:00 CET  = Oct 25 23:00 UTC = E + 82800 = 1792969200
  --            Oct 27 00:00 CET  = E + 169200 = 1793055600, Oct 28 00:00 CET = E + 255600 = 1793142000
  -- The day of Oct 25: 1792969200 - 1792879200 = 90000 s (25 h).
  -- create 2026-10-23 10:00 UTC (local noon Oct 23): floor Oct 23, target Oct 26: lower Oct 23, 24, 25.
  -- M1 2026-10-24 21:30 UTC = local 23:30 Oct 24: floor Oct 24, target Oct 27, last Oct 26: add p20261026.
  -- M2 2026-10-25 12:00 UTC = local 13:00 Oct 25 (CET): floor Oct 25, target Oct 28, last Oct 27: add p20261027.
  CREATE TABLE t.xe (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
  CALL tap.set_now('2026-10-23 10:00:00');
  SET SESSION time_zone = 'Europe/Berlin';
  CALL tap.lives_ok('CALL partman.create_parent(''t.xe'', ''created_at'', ''time'', ''1 day'', 2)', 'Berlin 1 day: create_parent');
  SET SESSION time_zone = '+00:00';
  CALL tap.partitions_are('t', 'xe', 'p20261023,p20261024,p20261025,pmax', 'Berlin 1 day: first layout');
  CALL tap.partition_bound_is('t', 'xe', 'p20261024', '1792879200', 'Berlin 1 day: Oct 24 ends at 00:00 CEST of Oct 25');
  CALL tap.partition_bound_is('t', 'xe', 'p20261025', '1792969200', 'Berlin 1 day: Oct 25 ends at 00:00 CET of Oct 26');
  CALL tap.query_is(REPLACE(REPLACE(REPLACE(@q_width, '%T', 'xe'), '%U', 'p20261025'), '%L', 'p20261024'),
                    '90000', 'Berlin 1 day: the day of the change is 25 hours wide');
  CALL tap.set_now('2026-10-24 21:30:00');
  CALL partman.run_maintenance_table('t.xe', NULL, FALSE);
  CALL tap.partitions_are('t', 'xe', 'p20261023,p20261024,p20261025,p20261026,pmax', 'Berlin 1 day: the evening before adds Oct 26');
  CALL tap.set_now('2026-10-25 12:00:00');
  CALL partman.run_maintenance_table('t.xe', NULL, FALSE);
  CALL tap.partitions_are('t', 'xe', 'p20261023,p20261024,p20261025,p20261026,p20261027,pmax', 'Berlin 1 day: exact final partition list');
  CALL tap.partition_bound_is('t', 'xe', 'p20261027', '1793142000', 'Berlin 1 day: Oct 27 ends at 00:00 CET of Oct 28');
  CALL tap.query_is(REPLACE(@q_incr, '%T', 'xe'), '0', 'Berlin 1 day: bounds strictly increasing');
  CALL tap.query_is('SELECT GROUP_CONCAT(CONVERT_TZ(FROM_UNIXTIME(CAST(PARTITION_DESCRIPTION AS SIGNED)), ''+00:00'', ''Europe/Berlin'') ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR '','') FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''xe'' AND PARTITION_NAME IN (''p20261023'', ''p20261024'', ''p20261025'')',
                    '2026-10-24 00:00:00,2026-10-25 00:00:00,2026-10-26 00:00:00', 'Berlin 1 day: the bounds are local midnights');
  -- 1792879199 / 1792879200 around the start of Oct 25, 1792969199 / 1792969200 around its end
  INSERT INTO t.xe (created_at) VALUES (FROM_UNIXTIME(1792879199)), (FROM_UNIXTIME(1792879200)),
                                       (FROM_UNIXTIME(1792969199)), (FROM_UNIXTIME(1792969200));
  CALL tap.partition_rows_is('t', 'xe', 'p20261024', 1, 'Berlin 1 day: last second of Oct 24');
  CALL tap.partition_rows_is('t', 'xe', 'p20261025', 2, 'Berlin 1 day: the whole 25 hour day');
  CALL tap.partition_rows_is('t', 'xe', 'p20261026', 1, 'Berlin 1 day: first second of Oct 26');
END$$
DELIMITER ;

CALL t.tz_dst_autumn_body();
DROP PROCEDURE IF EXISTS t.tz_dst_autumn_body;

SET SESSION time_zone = SYSTEM;
CALL tap.finish();
