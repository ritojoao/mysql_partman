-- The session time zone of whoever runs maintenance does not change the partitions of a TIMESTAMP table: the zone
-- stored in part_config.time_zone is used and the session zone is restored (pg_partman #865: UTC vs +10 sessions
-- made different partitions). Also across a daylight-saving border of a named zone (needs the time zone tables:
-- the docker images do not load them, the DST assertions are then reported as SKIP). DATETIME tables have no stored
-- zone: see tests/pending/test-mnt-tz-datetime-session.sql.
CALL tap.plan(21);
SET SESSION time_zone = '+00:00';
SET @partman_quiet = 1;
CALL tap.set_now('2026-11-01 12:00:00');

CREATE TABLE t.s1 (id BIGINT NOT NULL AUTO_INCREMENT, c TIMESTAMP NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.s2 (id BIGINT NOT NULL AUTO_INCREMENT, c TIMESTAMP NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.s3 (id BIGINT NOT NULL AUTO_INCREMENT, c TIMESTAMP NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.s1', 'c', '1 day', '{"premake": 2}');
CALL partman.create_partition('t.s2', 'c', '1 day', '{"premake": 2}');
CALL partman.create_partition('t.s3', 'c', '1 day', '{"premake": 2}');
CALL tap.query_is('SELECT GROUP_CONCAT(DISTINCT time_zone) FROM partman.part_config', '+00:00', 'the zone of the create_partition session is stored');

-- one instant: 2026-11-12 23:00 UTC = 13 Nov 09:00 at +10:00 = 12 Nov 12:00 at -11:00
CALL tap.set_now('2026-11-12 23:00:00');
CALL partman.run_maintenance_table('t.s1', NULL, 0);
SET SESSION time_zone = '+10:00';
CALL partman.run_maintenance_table('t.s2', NULL, 0);
CALL tap.query_is('SELECT @@session.time_zone', '+10:00', 'the caller zone is restored after the run');
SET SESSION time_zone = '-11:00';
CALL partman.run_maintenance_table('t.s3', NULL, 0);
CALL tap.query_is('SELECT @@session.time_zone', '-11:00', 'also for -11:00');
SET SESSION time_zone = '+00:00';

CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''s1'') = (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''s2'')', '1', 'a +10:00 session makes the same partitions as a UTC session');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''s1'') = (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''s3'')', '1', 'and so does a -11:00 session');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(upper_bound ORDER BY `position`) FROM partman.partitions WHERE table_name = ''s1'') = (SELECT GROUP_CONCAT(upper_bound ORDER BY `position`) FROM partman.partitions WHERE table_name = ''s3'')', '1', 'with the same bounds');
CALL tap.query_is('SELECT MAX(partition_name) FROM partman.partitions WHERE table_name = ''s1'' AND NOT is_pmax', 'p20261114', 'the last partition is the UTC date of the stored zone + premake');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''premake'' AND status = ''ok'' AND table_name IN (''s1'', ''s2'', ''s3'')', '3', 'one premake each');

-- a second maintenance from another zone finds nothing to do
SET SESSION time_zone = '+10:00';
CALL partman.run_maintenance();
SET SESSION time_zone = '+00:00';
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''premake'' AND status = ''ok'' AND table_name IN (''s1'', ''s2'', ''s3'')', '3', 'run_maintenance from another zone: no extra partitions');
CALL tap.query_is('SELECT GROUP_CONCAT(time_zone) FROM partman.part_config ORDER BY id', '+00:00,+00:00,+00:00', 'the stored zone is unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status IN (''error'', ''alert'')', '0', 'no error or alert');

-- a zone that is stored but unknown to the server (tables not loaded): that table fails, the others go on
CREATE TABLE t.s4 (id BIGINT NOT NULL AUTO_INCREMENT, c TIMESTAMP NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.s4', 'c', '1 day', '{"premake": 2}');
UPDATE partman.part_config SET time_zone = 'Mars/Olympus_Mons' WHERE table_name = 's4';
CALL tap.set_now('2026-11-20 12:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''s4'' AND status = ''error''', '1', 'an unknown stored zone is logged as an error for its table');
CALL tap.has_partition('t', 's1', 'p20261122', 'and the other tables are maintained');
CALL tap.query_is('SELECT @@session.time_zone', '+00:00', 'the session zone is intact after the failure');

-- DST border of a named zone: days of 23 and 25 hours, same result from any session zone
SET @tz_ok = (CONVERT_TZ('2026-01-01 00:00:00', '+00:00', 'Europe/Berlin') IS NOT NULL);
SET @z = IF(@tz_ok, 'Europe/Berlin', '+00:00');
SET @tap_skip_n = IF(@tz_ok, 0, 7), @tap_skip_reason = 'time zone tables not loaded';
SET SESSION time_zone = @z;
CALL tap.set_now('2026-03-27 12:00:00');
CREATE TABLE t.b1 (id BIGINT NOT NULL AUTO_INCREMENT, c TIMESTAMP NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.b2 (id BIGINT NOT NULL AUTO_INCREMENT, c TIMESTAMP NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.b1', 'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.b2', 'c', '1 day', '{"premake": 1}');
-- maintenance at 00:00:00 local on the 29th (the day with 23 hours), b1 from the Berlin session and b2 from +10:00
CALL tap.set_now('2026-03-29 00:00:00');
CALL partman.run_maintenance_table('t.b1', NULL, 0);
SET SESSION time_zone = '+10:00';
CALL partman.run_maintenance_table('t.b2', NULL, 0);
SET SESSION time_zone = @z;
CALL tap.query_is('SELECT CAST(b.PARTITION_DESCRIPTION AS SIGNED) - CAST(a.PARTITION_DESCRIPTION AS SIGNED) FROM information_schema.PARTITIONS a JOIN information_schema.PARTITIONS b ON b.TABLE_NAME = a.TABLE_NAME WHERE a.TABLE_SCHEMA = ''t'' AND b.TABLE_SCHEMA = ''t'' AND a.TABLE_NAME = ''b1'' AND a.PARTITION_NAME = ''p20260328'' AND b.PARTITION_NAME = ''p20260329''', '82800', 'the 29th of March has 23 hours (82800 s)');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(PARTITION_DESCRIPTION ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''b1'') = (SELECT GROUP_CONCAT(PARTITION_DESCRIPTION ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''b2'')', '1', 'maintenance from a +10:00 session gives the same bounds across the border');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name IN (''b1'', ''b2'') AND status IN (''error'', ''alert'')', '0', 'no error across the spring border');
CALL tap.query_is('SELECT COUNT(DISTINCT PARTITION_NAME) = COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''b1''', '1', 'partition names are distinct');

-- autumn border: 25 hour day on 2026-10-25, maintenance one second before local midnight from a +10:00 session
CALL tap.set_now('2026-10-23 12:00:00');
CREATE TABLE t.b3 (id BIGINT NOT NULL AUTO_INCREMENT, c TIMESTAMP NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.b3', 'c', '1 day', '{"premake": 1}');
CALL tap.set_now('2026-10-24 23:59:59');
SET SESSION time_zone = IF(@tz_ok, '+10:00', '+00:00');
CALL partman.run_maintenance_table('t.b3', NULL, 0);
SET SESSION time_zone = @z;
CALL tap.query_is('SELECT CAST(b.PARTITION_DESCRIPTION AS SIGNED) - CAST(a.PARTITION_DESCRIPTION AS SIGNED) FROM information_schema.PARTITIONS a JOIN information_schema.PARTITIONS b ON b.TABLE_NAME = a.TABLE_NAME WHERE a.TABLE_SCHEMA = ''t'' AND b.TABLE_SCHEMA = ''t'' AND a.TABLE_NAME = ''b3'' AND a.PARTITION_NAME = ''p20261024'' AND b.PARTITION_NAME = ''p20261025''', '90000', 'the 25th of October has 25 hours (90000 s)');
CALL tap.query_is('SELECT MAX(partition_name) FROM partman.partitions WHERE table_name = ''b3'' AND NOT is_pmax', 'p20261025', 'one second before local midnight the premake already holds the 25 hour day');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''b3'' AND status IN (''error'', ''alert'')', '0', 'no error across the autumn border');
SET @tap_skip_n = 0;
SET SESSION time_zone = '+00:00';
CALL tap.finish();
