-- time, '3 month' interval, DATETIME; maintenance runs in the first month of a quarter
CALL tap.plan(14);
CALL tap.set_now('2026-10-15 08:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''3 month'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'events', 'p202610,p202701,p202704,pmax', 'quarters named by the first month');
CALL tap.partition_bound_is('t', 'events', 'p202610', '''2027-01-01 00:00:00''', 'Q4 bound');
CALL tap.partition_bound_is('t', 'events', 'p202704', '''2027-07-01 00:00:00''', 'last bound');

INSERT INTO t.events (created_at) VALUES
  ('2026-10-01 00:00:00'), ('2026-12-31 23:59:59'), ('2027-01-01 00:00:00'), ('2027-06-30 23:59:59');
CALL tap.partition_rows_is('t', 'events', 'p202610', 2, 'both ends of Q4');
CALL tap.partition_rows_is('t', 'events', 'p202701', 1, 'first second of Q1');
CALL tap.partition_rows_is('t', 'events', 'p202704', 1, 'last second of Q2');

CALL tap.set_now('2027-01-20 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p202610,p202701,p202704,p202707,pmax', 'new quarter adds one');
CALL tap.partition_bound_is('t', 'events', 'p202707', '''2027-10-01 00:00:00''', 'Q3 bound');

CALL tap.set_now('2027-04-01 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p202610,p202701,p202704,p202707,p202710,pmax', 'next quarter adds one');
CALL tap.partition_bound_is('t', 'events', 'p202710', '''2028-01-01 00:00:00''', 'bound across the year end');

-- retention '6 month': on 2027-07-01 the cut equals the upper bound of Q4
UPDATE partman.part_config SET retention = '6 month', retention_keep_table = 0 WHERE table_name = 'events';
CALL tap.set_now('2027-04-01 00:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'events', 'p202610', 'cut 2026-10-01: Q4 not expired yet');
CALL tap.set_now('2027-07-01 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p202701,p202704,p202707,p202710,p202801,pmax', 'cut 2027-01-01: Q4 dropped, bound equals cut');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '2', 'Q4 rows gone');

CALL tap.finish();
