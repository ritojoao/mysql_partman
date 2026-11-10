-- time, yearly, DATETIME, leap day, jump of several years in one run, retention
CALL tap.plan(14);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''yearly'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'events', 'p2026,p2027,p2028,pmax', 'initial layout');
CALL tap.partition_bound_is('t', 'events', 'p2026', '''2027-01-01 00:00:00''', 'first bound');
CALL tap.partition_bound_is('t', 'events', 'p2028', '''2029-01-01 00:00:00''', 'last bound');

INSERT INTO t.events (created_at) VALUES
  ('2026-12-31 23:59:59'), ('2027-06-01 00:00:00'), ('2028-02-29 12:00:00'), ('2028-12-31 23:59:59');
CALL tap.partition_rows_is('t', 'events', 'p2026', 1, 'last second of 2026');
CALL tap.partition_rows_is('t', 'events', 'p2028', 2, 'leap day and last second of 2028');

CALL tap.set_now('2027-12-31 23:59:59');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p2026,p2027,p2028,p2029,pmax', 'still 2027: one year added');

CALL tap.set_now('2028-01-01 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p2026,p2027,p2028,p2029,p2030,pmax', 'New Year: one more');
CALL tap.partition_bound_is('t', 'events', 'p2030', '''2031-01-01 00:00:00''', 'bound after New Year');

-- jump of several years with retention in the same run
UPDATE partman.part_config SET retention = '2 year', retention_keep_table = 0 WHERE table_name = 'events';
CALL tap.set_now('2030-06-15 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance after a 2.5 year gap');
CALL tap.partitions_are('t', 'events', 'p2028,p2029,p2030,p2031,p2032,pmax', 'premake from 2030, 2026 and 2027 expired');
CALL tap.partition_bound_is('t', 'events', 'p2032', '''2033-01-01 00:00:00''', 'last bound');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '2', 'rows of 2026 and 2027 gone');
CALL tap.partition_rows_is('t', 'events', 'p2028', 2, 'rows of 2028 kept');

CALL tap.finish();
