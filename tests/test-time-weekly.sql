-- time, weekly (weeks start on Monday), DATETIME, created in mid-week
CALL tap.plan(16);
CALL tap.set_now('2026-11-11 15:30:00');  -- a Wednesday; its Monday is 2026-11-09

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''weekly'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'events', 'p20261109,p20261116,p20261123,pmax', 'first partition starts on the Monday');
CALL tap.partition_bound_is('t', 'events', 'p20261109', '''2026-11-16 00:00:00''', 'first bound');
CALL tap.partition_bound_is('t', 'events', 'p20261123', '''2026-11-30 00:00:00''', 'last bound');

INSERT INTO t.events (created_at) VALUES
  ('2026-11-09 00:00:00'), ('2026-11-15 23:59:59'), ('2026-11-16 00:00:00');
CALL tap.partition_rows_is('t', 'events', 'p20261109', 2, 'Monday 00:00:00 and Sunday 23:59:59 share a week');
CALL tap.partition_rows_is('t', 'events', 'p20261116', 1, 'next Monday starts the next week');
CALL tap.partition_rows_is('t', 'events', 'pmax', 0, 'pmax empty');

CALL tap.set_now('2026-11-15 23:59:59');  -- Sunday, still the first week
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p20261109,p20261116,p20261123,pmax', 'Sunday: nothing to add');

CALL tap.set_now('2026-11-16 00:00:00');  -- Monday, new week
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p20261109,p20261116,p20261123,p20261130,pmax', 'Monday: one week added');
CALL tap.partition_bound_is('t', 'events', 'p20261130', '''2026-12-07 00:00:00''', 'bound of the added week');

CALL tap.set_now('2026-12-02 09:00:00');  -- three weeks after creation
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261109,p20261116,p20261123,p20261130,p20261207,p20261214,pmax', 'three weeks later');
CALL tap.partition_bound_is('t', 'events', 'p20261214', '''2026-12-21 00:00:00''', 'last bound three weeks later');

CALL tap.set_now('2026-12-30 09:00:00');  -- Wednesday; its week crosses the year end
CALL partman.run_maintenance();
CALL tap.partition_bound_is('t', 'events', 'p20261228', '''2027-01-04 00:00:00''', 'week of 2026-12-28 ends in January');
CALL tap.partition_bound_is('t', 'events', 'p20270111', '''2027-01-18 00:00:00''', 'weeks continue into the new year');

CALL tap.query_is('SELECT COUNT(*) FROM t.events', '3', 'no rows lost');
SET @log_before = (SELECT COUNT(*) FROM partman.part_log);
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log', @log_before, 'idempotent: nothing logged');

CALL tap.finish();
