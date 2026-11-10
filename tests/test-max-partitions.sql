-- max_partitions_per_run: over the limit an alert is logged and nothing is created
CALL tap.plan(14);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 3)', 'create_parent');
CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,p20261113,pmax', 'initial layout');

-- default limit is 100; the gap below needs 203 partitions
CALL tap.set_now('2027-06-01 12:00:00');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.events', 'premake', 'alert', 1, 'alert logged');
CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,p20261113,pmax', 'nothing created');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''premake'' AND status = ''alert''
                      AND message LIKE ''%max_partitions_per_run (100)%''', '1', 'alert names the limit');
CALL tap.log_count_is('t.events', 'premake', 'ok', 0, 'no premake statement ran');

-- raising the limit lets the same run through
UPDATE partman.part_config SET max_partitions_per_run = 300 WHERE table_name = 'events';
CALL partman.run_maintenance();
CALL tap.partition_count_is('t', 'events', 208, '4 + 203 range partitions and pmax');
CALL tap.partition_bound_is('t', 'events', 'p20270604', '''2027-06-05 00:00:00''', 'last bound is premake days past today');
CALL tap.log_count_is('t.events', 'premake', 'alert', 1, 'no new alert');

-- lowering it blocks the next batch (four needed, two allowed)
UPDATE partman.part_config SET max_partitions_per_run = 2 WHERE table_name = 'events';
CALL tap.set_now('2027-06-05 12:00:00');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.events', 'premake', 'alert', 2, 'second alert');
CALL tap.partition_count_is('t', 'events', 208, 'still 208 partitions');

-- exactly the number needed is allowed
UPDATE partman.part_config SET max_partitions_per_run = 4 WHERE table_name = 'events';
CALL partman.run_maintenance();
CALL tap.partition_count_is('t', 'events', 212, 'limit equal to the need: four added');
CALL tap.has_partition('t', 'events', 'p20270608', 'last partition added');
CALL tap.log_count_is('t.events', 'premake', 'alert', 2, 'no third alert');

CALL tap.finish();
