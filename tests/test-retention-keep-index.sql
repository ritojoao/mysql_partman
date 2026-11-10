-- retention_keep_index = 0 drops the secondary indexes of archive tables, the primary key stays
CALL tap.plan(14);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at),
  KEY ix_payload (payload), KEY ix_created_payload (created_at, payload));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 3)', 'create_parent');
INSERT INTO t.events (created_at, payload) VALUES
  ('2026-11-10 08:00:00', 'a'), ('2026-11-10 09:00:00', 'b'), ('2026-11-11 08:00:00', 'c'),
  ('2026-11-12 08:00:00', 'd'), ('2026-11-13 08:00:00', 'e');
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 1, retention_keep_index = 0
 WHERE table_name = 'events';

-- cut = 2026-11-12 12:00: p20261110 and p20261111 expired
CALL tap.set_now('2026-11-14 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t', 'events_p20261110', 'first archive table exists');
CALL tap.has_table('t', 'events_p20261111', 'second archive table exists');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME IN (''events_p20261110'', ''events_p20261111'')
                      AND INDEX_NAME <> ''PRIMARY''', '0', 'no secondary index on either archive');
CALL tap.query_is('SELECT GROUP_CONCAT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events_p20261110''', 'PRIMARY', 'the primary key stays');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261110', '2', 'archive keeps its rows');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events'' AND INDEX_NAME <> ''PRIMARY''', '2',
                  'the parent keeps its indexes');
CALL tap.log_count_is('t.events', 'retention', 'ok', 10, 'create, remove partitioning, exchange, drop, drop index, twice');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''ok''
                    AND statement LIKE ''ALTER TABLE `t`.`events_p20261111` DROP INDEX `ix_created_payload`, DROP INDEX `ix_payload`''',
                  '1', 'one ALTER drops every secondary index');

-- keep_index = 1 keeps them
UPDATE partman.part_config SET retention_keep_index = 1 WHERE table_name = 'events';
CALL tap.set_now('2026-11-15 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t', 'events_p20261112', 'third archive table exists');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events_p20261112'' AND INDEX_NAME <> ''PRIMARY''', '2',
                  'retention_keep_index = 1 keeps the indexes');

-- dry run with keep_index = 0 plans the DROP INDEX and changes nothing
UPDATE partman.part_config SET retention_keep_index = 0 WHERE table_name = 'events';
CALL tap.set_now('2026-11-16 12:00:00');
CALL partman.run_maintenance_table('t.events', NULL, TRUE);
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''dry_run''
                    AND statement LIKE ''%`events_p20261113` DROP INDEX%''', '1', 'dry run plans the DROP INDEX');
CALL tap.hasnt_table('t', 'events_p20261113', 'dry run created no archive');
CALL tap.has_partition('t', 'events', 'p20261113', 'dry run kept the partition');

CALL tap.finish();
