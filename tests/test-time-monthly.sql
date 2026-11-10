-- time, monthly, DATE and DATETIME columns, started on the 31st, crossing a year end
CALL tap.plan(23);
CALL tap.set_now('2026-10-31 10:00:00');

CREATE TABLE t.m_dt (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.m_d (id BIGINT NOT NULL AUTO_INCREMENT, day DATE NOT NULL, PRIMARY KEY (id, day));
CALL tap.lives_ok('CALL partman.create_parent(''t.m_dt'', ''created_at'', ''time'', ''1 month'', 3)', 'create_parent DATETIME');
CALL tap.lives_ok('CALL partman.create_parent(''t.m_d'', ''day'', ''time'', ''monthly'', 3)', 'create_parent DATE');
CALL tap.partitions_are('t', 'm_dt', 'p202610,p202611,p202612,p202701,pmax', 'DATETIME: layout on the 31st');
CALL tap.partitions_are('t', 'm_d', 'p202610,p202611,p202612,p202701,pmax', 'DATE: layout on the 31st');
CALL tap.partition_bound_is('t', 'm_dt', 'p202610', '''2026-11-01 00:00:00''', 'DATETIME: first bound');
CALL tap.partition_bound_is('t', 'm_d', 'p202610', '''2026-11-01''', 'DATE: first bound has no time');
CALL tap.partition_bound_is('t', 'm_d', 'p202701', '''2027-02-01''', 'DATE: bound across the year end');

INSERT INTO t.m_dt (created_at) VALUES
  ('2026-10-31 23:59:59'), ('2026-11-01 00:00:00'), ('2026-12-31 23:59:59'), ('2027-01-01 00:00:00');
INSERT INTO t.m_d (day) VALUES ('2026-10-31'), ('2026-11-01'), ('2026-12-31'), ('2027-01-01');
CALL tap.partition_rows_is('t', 'm_dt', 'p202610', 1, 'DATETIME: last second of October');
CALL tap.partition_rows_is('t', 'm_dt', 'p202611', 1, 'DATETIME: first second of November');
CALL tap.partition_rows_is('t', 'm_dt', 'p202612', 1, 'DATETIME: last second of the year');
CALL tap.partition_rows_is('t', 'm_dt', 'p202701', 1, 'DATETIME: first second of the new year');
CALL tap.partition_rows_is('t', 'm_d', 'p202612', 1, 'DATE: 12-31 in December');
CALL tap.partition_rows_is('t', 'm_d', 'p202701', 1, 'DATE: 01-01 in January');

CALL tap.set_now('2026-11-30 23:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'm_dt', 'p202610,p202611,p202612,p202701,p202702,pmax', 'DATETIME: one month added');
CALL tap.partitions_are('t', 'm_d', 'p202610,p202611,p202612,p202701,p202702,pmax', 'DATE: one month added');
CALL tap.partition_bound_is('t', 'm_dt', 'p202702', '''2027-03-01 00:00:00''', 'DATETIME: February bound');

CALL tap.set_now('2027-01-31 23:00:00');  -- 31st again, in the new year
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'm_dt', 'p202610,p202611,p202612,p202701,p202702,p202703,p202704,pmax', 'DATETIME: Jan 31 adds Mar and Apr');
CALL tap.partitions_are('t', 'm_d', 'p202610,p202611,p202612,p202701,p202702,p202703,p202704,pmax', 'DATE: Jan 31 adds Mar and Apr');

CALL tap.set_now('2027-03-31 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'm_dt', 'p202706', 'March 31 does not skip April or May');
CALL tap.partition_bound_is('t', 'm_dt', 'p202706', '''2027-07-01 00:00:00''', 'last bound');

-- retention '2 month' on the 31st: cut is 2027-01-31 12:00:00
UPDATE partman.part_config SET retention = '2 month', retention_keep_table = 0 WHERE table_name = 'm_dt';
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'm_dt', 'p202701,p202702,p202703,p202704,p202705,p202706,pmax', 'retention drops Oct-Dec');
CALL tap.query_is('SELECT COUNT(*) FROM t.m_dt', '1', 'DATETIME: only the January row is left');
CALL tap.has_partition('t', 'm_d', 'p202610', 'DATE table has no retention and keeps everything');

CALL tap.finish();
