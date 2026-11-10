-- time, daily, DATETIME, premake 3, retention by DROP
CALL tap.plan(12);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 3)', 'create_parent');
CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,p20261113,pmax', 'initial layout');
CALL tap.partition_bound_is('t', 'events', 'p20261113', '''2026-11-14 00:00:00''', 'last bound');

INSERT INTO t.events (created_at) VALUES
  ('2026-11-10 08:00:00'), ('2026-11-11 09:00:00'), ('2026-11-12 10:00:00'), ('2026-11-13 23:59:59');
CALL tap.partition_rows_is('t', 'events', 'pmax', 0, 'pmax empty');

CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance two days later');
CALL tap.partitions_are('t', 'events',
  'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,pmax', 'premake keeps 3 ahead');

UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 0 WHERE table_name = 'events';
CALL tap.set_now('2026-11-14 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance with retention');
CALL tap.partitions_are('t', 'events',
  'p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,pmax', 'expired partitions dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '2', 'rows left');

SET @log_before = (SELECT COUNT(*) FROM partman.part_log);
CALL tap.set_now('2026-11-14 13:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance again');
CALL tap.partitions_are('t', 'events',
  'p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,pmax', 'idempotent: same layout');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log', @log_before, 'idempotent: nothing logged');

CALL tap.finish();
