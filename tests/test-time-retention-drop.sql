-- retention by DROP: only fully expired partitions, the newest is never dropped, rows are gone
CALL tap.plan(14);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 3)', 'create_parent');
CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,p20261113,pmax', 'initial layout');

CALL tap.set_now('2026-11-20 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,p20261121,p20261122,p20261123,pmax',
  'ten days later, no retention yet');
INSERT INTO t.events (created_at) VALUES
  ('2026-11-10 12:00:00'), ('2026-11-11 12:00:00'), ('2026-11-12 12:00:00'), ('2026-11-13 12:00:00'),
  ('2026-11-14 12:00:00'), ('2026-11-15 12:00:00'), ('2026-11-16 12:00:00'), ('2026-11-17 12:00:00'),
  ('2026-11-18 12:00:00'), ('2026-11-19 12:00:00'), ('2026-11-20 12:00:00');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '11', 'one row per day');

-- cut = 2026-11-14 23:59:59: p20261113 (bound 11-14 00:00) expired, p20261114 (bound 11-15 00:00) only partly
UPDATE partman.part_config SET retention = '5 day', retention_keep_table = 0 WHERE table_name = 'events';
CALL tap.set_now('2026-11-19 23:59:59');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,p20261121,p20261122,p20261123,pmax',
  'only fully expired partitions dropped');
CALL tap.partition_rows_is('t', 'events', 'p20261114', 1, 'partly expired partition keeps its row');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '7', 'rows of the dropped partitions are gone');

-- cut = 2026-11-15 00:00:00 equals the bound of p20261114: "at or below" expires it
CALL tap.set_now('2026-11-20 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,p20261121,p20261122,p20261123,pmax',
  'bound equal to the cut expires');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '6', 'six rows left');
CALL tap.log_count_is('t.events', 'retention', 'ok', 2, 'one DROP statement per run');
CALL tap.hasnt_table('t', 'events_p20261110', 'no archive table with retention_keep_table = 0');

-- far in the future with premake blocked: everything expires but the newest partition stays
UPDATE partman.part_config SET retention = '1 day', max_partitions_per_run = 5 WHERE table_name = 'events';
CALL tap.set_now('2027-06-01 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p20261123,pmax', 'the newest partition is never dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '0', 'all rows expired');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'no errors');

CALL tap.finish();
