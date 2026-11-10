-- retention_keep_table = 1, archive tables in the same schema; an existing archive table stops retention
CALL tap.plan(16);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 3)', 'create_parent');
INSERT INTO t.events (created_at) VALUES
  ('2026-11-10 08:00:00'), ('2026-11-10 09:00:00'), ('2026-11-11 08:00:00'),
  ('2026-11-12 08:00:00'), ('2026-11-13 08:00:00');
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 1 WHERE table_name = 'events';

-- cut = 2026-11-11 12:00: only p20261110 (bound 11-11 00:00) expired
CALL tap.set_now('2026-11-13 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,pmax', 'expired partition removed from the table');
CALL tap.has_table('t', 'events_p20261110', 'archive table exists');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261110', '2', 'archive holds the rows');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events_p20261110'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'archive table is not partitioned');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '3', 'parent keeps the other rows');

-- cut = 2026-11-13 12:00: p20261111 and p20261112 expired
CALL tap.set_now('2026-11-15 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261113,p20261114,p20261115,p20261116,p20261117,p20261118,pmax', 'two more archived');
CALL tap.query_is('SELECT GROUP_CONCAT(TABLE_NAME ORDER BY TABLE_NAME) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^events_p[0-9]+$''',
                  'events_p20261110,events_p20261111,events_p20261112', 'one archive table per partition');
CALL tap.query_is('SELECT CONCAT_WS('','', (SELECT COUNT(*) FROM t.events_p20261110), (SELECT COUNT(*) FROM t.events_p20261111),
                                    (SELECT COUNT(*) FROM t.events_p20261112))',
                  '2,1,1', 'archived rows');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '1', 'parent keeps only the live row');
CALL tap.log_count_is('t.events', 'retention', 'ok', 12, 'create, remove partitioning, exchange, drop for each of three');

-- an archive table that already exists: retention logs an error and keeps the partition
CREATE TABLE t.events_p20261113 (id INT);
INSERT INTO t.events_p20261113 VALUES (1);
CALL tap.set_now('2026-11-16 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'events', 'p20261113', 'partition kept');
CALL tap.log_count_is('t.events', 'retention', 'error', 1, 'one retention error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error'' AND message LIKE ''%already exists and holds rows%''',
                  '1', 'error is table exists');
CALL tap.partition_rows_is('t', 'events', 'p20261113', 1, 'partition still holds its row');
CALL tap.has_partition('t', 'events', 'p20261119', 'premake still ran');

CALL tap.finish();
