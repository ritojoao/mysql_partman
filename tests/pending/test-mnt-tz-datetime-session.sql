-- PENDING: DATETIME tables depend on the time zone of the session that runs maintenance
-- A DATETIME table has no stored zone (part_config.time_zone is NULL): run_maintenance uses NOW() of the calling
-- session. The same instant (2026-11-12 23:00 UTC) run from a UTC session and from a +10:00 session (13 Nov 09:00)
-- gives different partitions: p20261114 vs p20261115 as the last one with premake 2. A DBA expects the same layout
-- from the event scheduler, a cron session and a manual call. Expected: either the zone of the create_partition
-- session is stored for DATETIME tables too, or maintenance runs in a fixed zone. TIMESTAMP tables already do this
-- (tests/test-mnt-timezone.sql).
-- Documented behaviour (docs/faq.md, DATE and DATETIME: now is NOW() in the session of the call), so a lacuna, not a bug.
-- Source: PGP #865 (maintenance called from a UTC session and from a +10 session created different partitions).
CALL tap.plan(2);
SET SESSION time_zone = '+00:00';
SET @partman_quiet = 1;
CALL tap.set_now('2026-11-01 12:00:00');
CREATE TABLE t.d1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.d2 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.d1', 'c', '1 day', '{"premake": 2}');
CALL partman.create_partition('t.d2', 'c', '1 day', '{"premake": 2}');
CALL tap.set_now('2026-11-12 23:00:00');
CALL partman.run_maintenance_table('t.d1', NULL, 0);
SET SESSION time_zone = '+10:00';
CALL partman.run_maintenance_table('t.d2', NULL, 0);
SET SESSION time_zone = '+00:00';
CALL tap.query_is('SELECT MAX(partition_name) FROM partman.partitions WHERE table_name = ''d2'' AND NOT is_pmax', 'p20261114', 'a +10:00 session makes the same last partition as a UTC session');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''d1'') = (SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''d2'')', '1', 'and the same layout');
CALL tap.finish();
