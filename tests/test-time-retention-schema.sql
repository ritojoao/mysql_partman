-- retention_schema: archive tables go to another schema (t_archive); an unknown schema logs an error
CALL tap.plan(14);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 3)', 'create_parent');
INSERT INTO t.events (created_at) VALUES
  ('2026-11-10 08:00:00'), ('2026-11-10 09:00:00'), ('2026-11-11 08:00:00'),
  ('2026-11-12 08:00:00'), ('2026-11-13 08:00:00');
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 1, retention_schema = 't_archive'
 WHERE table_name = 'events';

CALL tap.set_now('2026-11-13 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,pmax', 'expired partition removed');
CALL tap.has_table('t_archive', 'events_p20261110', 'archive table in t_archive');
CALL tap.hasnt_table('t', 'events_p20261110', 'no archive table in the parent schema');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.events_p20261110', '2', 'archive holds the rows');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t_archive'' AND TABLE_NAME = ''events_p20261110'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'archive table is not partitioned');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '3', 'parent keeps the other rows');

CALL tap.set_now('2026-11-15 12:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT GROUP_CONCAT(TABLE_NAME ORDER BY TABLE_NAME) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t_archive''',
                  'events_p20261110,events_p20261111,events_p20261112', 'three archive tables');
CALL tap.query_is('SELECT CONCAT_WS('','', (SELECT COUNT(*) FROM t_archive.events_p20261110),
                                    (SELECT COUNT(*) FROM t_archive.events_p20261111),
                                    (SELECT COUNT(*) FROM t_archive.events_p20261112))',
                  '2,1,1', 'archived rows');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME <> ''events''',
                  '0', 'parent schema has only the parent table');

-- a schema that does not exist: error logged, partition kept
UPDATE partman.part_config SET retention_schema = 'no_such_schema' WHERE table_name = 'events';
CALL tap.set_now('2026-11-16 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'events', 'p20261113', 'partition kept');
CALL tap.log_count_is('t.events', 'retention', 'error', 1, 'one retention error');
-- MySQL: the exact error number. MariaDB (measured on 11.8): errno 1, 'No such file or directory' (the .par file of the partition cannot be written).
CALL tap.query_is(CONCAT('SELECT COUNT(*) > 0 FROM partman.part_log l JOIN partman.part_config c ON c.id = l.config_id WHERE c.table_schema = ''t'' AND c.table_name = ''events'' AND l.action = ''retention'' AND l.status = ''error'' AND ',
                         IF(partman._server_flavor() = 'mariadb',
                            'l.message LIKE ''%errno 1:%'' AND l.message LIKE ''%No such file or directory%''',
                            'l.message LIKE ''%errno 1049:%''')),
                  '1', 'error is unknown database');
CALL tap.partition_rows_is('t', 'events', 'p20261113', 1, 'partition still holds its row');

CALL tap.finish();
