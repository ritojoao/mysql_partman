-- The partition bounds of a managed table do not depend on the time_zone of the session that calls run_maintenance:
-- the product stores a time zone per table (part_config.time_zone) and enters it for the run. Checked for a TIMESTAMP table
-- (RANGE (UNIX_TIMESTAMP(col)), integer bounds, names in the table's zone) and for a DATETIME table (literal bounds).
-- Fixed offsets only: the docker images have no time zone tables (test-tz-dst-*.sql cover named zones when loaded).
CALL tap.plan(13);
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.ts (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.ts', 'created_at', 'time', '1 day', 3);
CREATE TABLE t.dt (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.dt', 'created_at', 'time', '1 day', 3);
CALL tap.query_is('SELECT time_zone FROM partman.part_config WHERE table_name = ''ts''', '+00:00', 'the TIMESTAMP table remembers the zone it was created in');
CALL tap.partition_bound_is('t', 'ts', 'p20261113', '1794614400', 'setup: last bound is 2026-11-14 00:00 UTC');

-- the caller works in +10:00; its clock says 2026-11-12 22:00, which is 12:00 UTC
SET SESSION time_zone = '+10:00';
CALL tap.set_now('2026-11-12 22:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance from a +10:00 session');
CALL tap.partition_bound_is('t', 'ts', 'p20261113', '1794614400', 'existing bound did not move');
CALL tap.partition_bound_is('t', 'ts', 'p20261115', '1794787200', 'new partition ends at 2026-11-16 00:00 UTC, not 00:00 in +10:00');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ts''',
                  'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,pmax', 'names are the days in the table zone (premake 3 from 11-12)');
CALL tap.query_is('SELECT @@SESSION.time_zone', '+10:00', 'the caller''s time zone is restored');
CALL tap.partition_bound_is('t', 'dt', 'p20261115', '''2026-11-16 00:00:00''', 'DATETIME table: literal bound from the same run');

-- and from a -08:00 session, a day later
SET SESSION time_zone = '-08:00';
CALL tap.set_now('2026-11-13 04:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance from a -08:00 session');
CALL tap.partition_bound_is('t', 'ts', 'p20261116', '1794873600', 'new bound is 2026-11-17 00:00 UTC');
CALL tap.query_is('SELECT time_zone FROM partman.part_config WHERE table_name = ''ts''', '+00:00', 'the stored zone did not change');
CALL tap.query_is('SELECT COUNT(DISTINCT PARTITION_DESCRIPTION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ts'' AND PARTITION_NAME <> ''pmax''',
                  '7', 'every bound distinct (no duplicate from a shifted grid)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '0', 'no error from any session zone');

CALL tap.finish();
