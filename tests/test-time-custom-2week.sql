-- time, '2 week': two-week partitions starting on a Monday, DATE and DATETIME, retention
CALL tap.plan(16);
CALL tap.set_now('2026-11-11 15:30:00');  -- a Wednesday; its Monday is 2026-11-09

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''2 week'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'events', 'p20261109,p20261123,p20261207,pmax', 'two-week steps from the Monday');
CALL tap.partition_bound_is('t', 'events', 'p20261109', '''2026-11-23 00:00:00''', 'first bound');
CALL tap.partition_bound_is('t', 'events', 'p20261207', '''2026-12-21 00:00:00''', 'last bound');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''events''', '2 week', 'stored form');

INSERT INTO t.events (created_at) VALUES ('2026-11-09 00:00:00'), ('2026-11-22 23:59:59'), ('2026-11-23 00:00:00');
CALL tap.partition_rows_is('t', 'events', 'p20261109', 2, 'both ends of the first fortnight');
CALL tap.partition_rows_is('t', 'events', 'p20261123', 1, 'second fortnight starts on the Monday');

CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p20261109,p20261123,p20261207,pmax', 'same day: nothing added');

CALL tap.set_now('2026-11-16 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p20261109,p20261123,p20261207,p20261221,pmax', 'a week later: one added');
CALL tap.partition_bound_is('t', 'events', 'p20261221', '''2027-01-04 00:00:00''', 'bound across the year end');

CALL tap.set_now('2026-12-14 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p20261109,p20261123,p20261207,p20261221,p20270104,p20270118,pmax', 'four weeks later: two added');

UPDATE partman.part_config SET retention = '4 week', retention_keep_table = 0 WHERE table_name = 'events';
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'events', 'p20261109', 'cut 2026-11-16: first fortnight not expired');
CALL tap.set_now('2026-12-21 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p20261123,p20261207,p20261221,p20270104,p20270118,pmax', 'cut 2026-11-23 equals the bound: dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '1', 'rows of the dropped fortnight are gone');

-- DATE column
CREATE TABLE t.d (id BIGINT NOT NULL AUTO_INCREMENT, d DATE NOT NULL, PRIMARY KEY (id, d));
CALL tap.set_now('2026-11-11 15:30:00');
CALL tap.lives_ok('CALL partman.create_parent(''t.d'', ''d'', ''time'', ''2 weeks'', 1)', 'create_parent on DATE');
CALL tap.partition_bound_is('t', 'd', 'p20261109', '''2026-11-23''', 'DATE bound has no time part');
CALL tap.finish();
