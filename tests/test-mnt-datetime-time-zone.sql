-- option time_zone of create_partition for DATETIME and DATE tables (1.1.0, opt-in).
-- A DATETIME or DATE table has no zone of its own: with part_config.time_zone NULL (the default, unchanged)
-- run_maintenance uses NOW() of the calling session, so the same instant from a UTC session and from a +10:00
-- session gives different partitions (documented in docs/faq.md; pinned below as the default). With the option
-- the zone is stored and maintenance enters it (_tz_enter) whoever calls, as it does for TIMESTAMP tables
-- (tests/test-mnt-timezone.sql). The initial partitions use "now" in that zone too. part_log and
-- maintenance_last_run stay in the zone of the caller. Source: PGP #865.
CALL tap.plan(30);
SET SESSION time_zone = '+00:00';
SET @partman_quiet = 1;
CALL tap.set_now('2026-11-01 20:00:00');
CREATE TABLE t.d1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.d2 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.d3 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.dd1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATE NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.dd2 (id BIGINT NOT NULL AUTO_INCREMENT, c DATE NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.n1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.n2 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.n3 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.d1', 'c', '1 day', '{"premake": 2, "time_zone": "+00:00"}');
CALL partman.create_partition('t.d2', 'c', '1 day', '{"premake": 2, "time_zone": "+00:00"}');
CALL partman.create_partition('t.dd1', 'c', '1 day', '{"premake": 2, "time_zone": "+00:00"}');
CALL partman.create_partition('t.dd2', 'c', '1 day', '{"premake": 2, "time_zone": "+00:00"}');
CALL partman.create_partition('t.n1', 'c', '1 day', '{"premake": 2}');
CALL partman.create_partition('t.n2', 'c', '1 day', '{"premake": 2}');
-- created from a +10:00 session, where the instant is 2026-11-02 06:00
SET SESSION time_zone = '+10:00';
CALL partman.create_partition('t.d3', 'c', '1 day', '{"premake": 2, "time_zone": "+00:00"}');
CALL partman.create_partition('t.n3', 'c', '1 day', '{"premake": 2}');
SET SESSION time_zone = '+00:00';
CALL tap.query_is('SELECT GROUP_CONCAT(time_zone ORDER BY table_name) FROM partman.part_config WHERE table_schema = ''t'' AND table_name IN (''d1'', ''d2'', ''d3'', ''dd1'', ''dd2'')', '+00:00,+00:00,+00:00,+00:00,+00:00', 'the option is stored in part_config.time_zone');
CALL tap.query_is('SELECT MIN(partition_name) FROM partman.partitions WHERE table_name = ''d1'' AND NOT is_pmax', 'p20261101', 'created from UTC: first partition is the UTC day');
CALL tap.query_is('SELECT MIN(partition_name) FROM partman.partitions WHERE table_name = ''d3'' AND NOT is_pmax', 'p20261101', 'created from +10:00 with the option: the same first partition');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''d1'') = (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''d3'')', '1', 'and the same initial layout');
CALL tap.query_is('SELECT MIN(partition_name) FROM partman.partitions WHERE table_name = ''n3'' AND NOT is_pmax', 'p20261102', 'without the option (NULL) the creating session decides, as before');
CALL tap.query_is('SELECT time_zone IS NULL FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''n3''', '1', 'no option: time_zone stays NULL');

CALL tap.set_now('2026-11-12 23:00:00');
CALL partman.run_maintenance_table('t.d1', NULL, 0);
CALL partman.run_maintenance_table('t.dd1', NULL, 0);
CALL partman.run_maintenance_table('t.n1', NULL, 0);
SET SESSION time_zone = '+10:00';
CALL partman.run_maintenance_table('t.d2', NULL, 0);
CALL partman.run_maintenance_table('t.dd2', NULL, 0);
CALL partman.run_maintenance_table('t.n2', NULL, 0);
CALL tap.query_is('SELECT @@SESSION.time_zone', '+10:00', 'the zone of the caller is back after maintenance');
CALL tap.query_is('SELECT DATE_FORMAT(maintenance_last_run, ''%Y-%m-%d %H:%i:%s'') FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''d2''', '2026-11-13 09:00:00', 'maintenance_last_run is in the zone of the caller (+10:00)');
CALL tap.query_is('SELECT DATE_FORMAT(MAX(logged_at), ''%Y-%m-%d %H:%i:%s'') FROM partman.part_log WHERE table_schema = ''t'' AND table_name = ''d2''', '2026-11-13 09:00:00', 'part_log.logged_at is in the zone of the caller (+10:00)');
SET SESSION time_zone = '+00:00';
CALL tap.query_is('SELECT DATE_FORMAT(maintenance_last_run, ''%Y-%m-%d %H:%i:%s'') FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''d1''', '2026-11-12 23:00:00', 'a UTC caller reads its own zone');
CALL tap.query_is('SELECT MAX(partition_name) FROM partman.partitions WHERE table_name = ''d1'' AND NOT is_pmax', 'p20261114', 'UTC session: last partition p20261114');
CALL tap.query_is('SELECT MAX(partition_name) FROM partman.partitions WHERE table_name = ''d2'' AND NOT is_pmax', 'p20261114', 'a +10:00 session makes the same last partition');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''d1'') = (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''d2'')', '1', 'DATETIME with the option: same layout from both sessions');
CALL tap.query_is('SELECT MAX(partition_name) FROM partman.partitions WHERE table_name = ''dd2'' AND NOT is_pmax', 'p20261114', 'DATE with the option: the +10:00 session makes the UTC last partition');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''dd1'') = (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''dd2'')', '1', 'DATE with the option: same layout');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_schema = ''t'' AND status IN (''error'', ''alert'')', '0', 'no error or alert in part_log');
-- the default, documented: without the option the session decides
CALL tap.query_is('SELECT MAX(partition_name) FROM partman.partitions WHERE table_name = ''n1'' AND NOT is_pmax', 'p20261114', 'default (NULL), UTC session: p20261114');
CALL tap.query_is('SELECT MAX(partition_name) FROM partman.partitions WHERE table_name = ''n2'' AND NOT is_pmax', 'p20261115', 'default (NULL), +10:00 session: p20261115 (documented, docs/faq.md)');
-- all tables at once from a +10:00 session: tables with the option add nothing (n1 and n2 follow it, see above)
SET SESSION time_zone = '+10:00';
CALL partman.run_maintenance();
SET SESSION time_zone = '+00:00';
CALL tap.query_is('SELECT MAX(partition_name) FROM partman.partitions WHERE table_name = ''d1'' AND NOT is_pmax', 'p20261114', 'run_maintenance from +10:00 leaves d1 alone');
CALL tap.query_is('SELECT MAX(partition_name) FROM partman.partitions WHERE table_name = ''d2'' AND NOT is_pmax', 'p20261114', 'and d2');
-- refusals, and nothing created
CREATE TABLE t.bad1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.ts1 (id BIGINT NOT NULL AUTO_INCREMENT, c TIMESTAMP NOT NULL, PRIMARY KEY (id, c));
CALL tap.throws_ok('CALL partman.create_partition(''t.bad1'', ''c'', ''1 day'', ''{"premake": 1, "time_zone": "Mars/Olympus_Mons"}'')', 'unknown time_zone', 'an unknown zone is refused');
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''bad1'') + (SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''bad1'' AND PARTITION_NAME IS NOT NULL)', '0', 'nothing was created');
CALL tap.query_is('SELECT @@SESSION.time_zone', '+00:00', 'the session zone is as it was after the refusal');
CALL tap.throws_ok('CALL partman.create_partition(''t.bad1'', ''c'', ''1 day'', ''{"premake": 1, "time_zone": 5}'')', 'must be a string', 'a number is refused');
CALL tap.throws_ok('CALL partman.create_partition(''t.bad1'', ''c'', ''1 day'', CONCAT(''{"premake": 1, "time_zone": "'', REPEAT(''a'', 65), ''"}''))', 'must be a string of 1 to 64', 'more than 64 characters is refused');
CALL tap.throws_ok('CALL partman.create_partition(''t.ts1'', ''c'', ''1 day'', ''{"premake": 1, "time_zone": "+00:00"}'')', 'needs a DATE or DATETIME', 'the option is refused on a TIMESTAMP table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''bad1'', ''ts1'')', '0', 'and nothing was registered');
CALL partman.create_partition('t.bad1', 'c', '1 day', '{"premake": 1, "time_zone": null}');
CALL tap.query_is('SELECT time_zone IS NULL FROM partman.part_config WHERE table_name = ''bad1''', '1', 'a null option is the same as none');
CALL partman.dump_partitioned_table_definition('t.d1');
SELECT statement INTO @tzd_dump FROM partman.partman_result WHERE kind = 'create_partition';
CALL tap.matches(@tzd_dump, 'time_zone', 'dump: time_zone option of a table that has it');
CALL partman.dump_partitioned_table_definition('t.n1');
SELECT statement LIKE '%time_zone%' INTO @tzd_dump FROM partman.partman_result WHERE kind = 'create_partition';
CALL tap.is(@tzd_dump, '0', 'dump: nothing for a table without it');
CALL tap.finish();
