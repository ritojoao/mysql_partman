-- retention after an interrupted archive: reuse an empty archive table, finish after EXCHANGE, never overwrite rows
CALL tap.plan(24);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 5)', 'create_parent');
INSERT INTO t.events (created_at) VALUES
  ('2026-11-10 08:00:00'), ('2026-11-10 09:00:00'), ('2026-11-11 08:00:00'), ('2026-11-12 08:00:00'),
  ('2026-11-13 08:00:00'), ('2026-11-14 08:00:00'), ('2026-11-15 08:00:00');
UPDATE partman.part_config SET retention = '1 day', retention_keep_table = 1 WHERE table_name = 'events';

-- p20261110: run stopped after CREATE TABLE LIKE (archive empty, still partitioned)
CREATE TABLE t.events_p20261110 LIKE t.events;
-- p20261111: run stopped after REMOVE PARTITIONING (archive empty, plain)
CREATE TABLE t.events_p20261111 LIKE t.events;
ALTER TABLE t.events_p20261111 REMOVE PARTITIONING;
-- p20261112: an unrelated table with rows under the archive name
CREATE TABLE t.events_p20261112 LIKE t.events;
ALTER TABLE t.events_p20261112 REMOVE PARTITIONING;
INSERT INTO t.events_p20261112 VALUES (777, '2000-01-01 00:00:00');
-- p20261114: run stopped after EXCHANGE (archive holds the rows, partition is empty)
CREATE TABLE t.events_p20261114 LIKE t.events;
ALTER TABLE t.events_p20261114 REMOVE PARTITIONING;
ALTER TABLE t.events EXCHANGE PARTITION p20261114 WITH TABLE t.events_p20261114;

-- cut = 2026-11-16 12:00: p20261110 to p20261115 expired
CALL tap.set_now('2026-11-17 12:00:00');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.events', 'retention', 'error', 1, 'one retention error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''
                    AND message LIKE ''archive table `t`.`events_p20261112` already exists and holds rows; partition p20261112 not archived; move or empty that table''',
                  '1', 'the error names the table and the partition');
CALL tap.has_partition('t', 'events', 'p20261112', 'that partition is kept');
CALL tap.partition_rows_is('t', 'events', 'p20261112', 1, 'with its row');
CALL tap.query_is('SELECT GROUP_CONCAT(id) FROM t.events_p20261112', '777', 'the other table is untouched');

CALL tap.hasnt_partition('t', 'events', 'p20261110', 'empty partitioned archive reused: partition gone');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events_p20261110'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'and the archive is no longer partitioned');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261110', '2', 'with the rows');
CALL tap.hasnt_partition('t', 'events', 'p20261111', 'empty plain archive reused: partition gone');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261111', '1', 'with its row');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261113', '1', 'p20261113 archived as usual, after the error');
CALL tap.hasnt_partition('t', 'events', 'p20261114', 'archive filled by an interrupted EXCHANGE: partition dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261114', '1', 'its rows are still there');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261115', '1', 'p20261115 archived');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''events''', '1',
                  'maintenance_last_run is NULL after an error');
CALL tap.has_partition('t', 'events', 'p20261122', 'premake still ran');
CALL tap.log_count_is('t.events', NULL, 'error', 1, 'no other error');

-- same again: still no overwrite
CALL tap.lives_ok('CALL partman.run_maintenance()', 'second run');
CALL tap.log_count_is('t.events', 'retention', 'error', 2, 'the same error again');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261112', '1', 'the other table still has its single row');

-- the unrelated rows are gone: the empty table is reused
DELETE FROM t.events_p20261112;
CALL partman.run_maintenance();
CALL tap.hasnt_partition('t', 'events', 'p20261112', 'empty archive reused: partition gone');
CALL tap.query_is('SELECT GROUP_CONCAT(created_at) FROM t.events_p20261112', '2026-11-12 08:00:00', 'archive holds the partition rows');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''events''', '0',
                  'clean run sets maintenance_last_run');

CALL tap.finish();
