-- drop_partition_time: apply retention once to a time table, with the given values or the configured
-- ones (NULL), without changing part_config. Same code as maintenance (drop, or exchange into archive tables).
CALL tap.plan(31);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition_time('t.events', '2026-11-20 00:00:00');
INSERT INTO t.events (created_at) VALUES
  ('2026-11-10 08:00:00'), ('2026-11-11 08:00:00'), ('2026-11-12 08:00:00'), ('2026-11-13 08:00:00'), ('2026-11-14 08:00:00'),
  ('2026-11-15 08:00:00'), ('2026-11-16 08:00:00'), ('2026-11-17 08:00:00'), ('2026-11-18 08:00:00'), ('2026-11-19 08:00:00'),
  ('2026-11-20 08:00:00');
CALL tap.partition_count_is('t', 'events', 12, 'setup: p20261110 through p20261120 and pmax');
CALL tap.set_now('2026-11-16 12:00:00');

-- nothing configured, nothing given
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.events'', NULL, NULL, NULL, 0)', '^partman: no retention', 'no retention anywhere');

-- dry run: the statement, nothing changed
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.events'', ''2 day'', 0, NULL, 1)', 'dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'one statement planned');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `t`.`events` DROP PARTITION `p20261110`, `p20261111`, `p20261112`, `p20261113`', 'the partitions that expired');
CALL tap.partition_count_is('t', 'events', 12, 'dry run changed nothing');
CALL tap.log_count_is('t.events', 'retention', 'dry_run', 1, 'dry run logged');

-- real run, explicit values: DROP
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.events'', ''2 day'', 0, NULL, 0)', 'drop with explicit values');
CALL tap.partitions_are('t', 'events', 'p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,pmax', 'expired partitions dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '7', 'their rows went with them');
CALL tap.query_is('SELECT CONCAT(COALESCE(retention, ''-''), '' '', retention_keep_table, '' '', COALESCE(retention_schema, ''-''), '' '', COALESCE(maintenance_last_run, ''-''))
                     FROM partman.part_config WHERE table_name = ''events''', '- 1 - -', 'part_config unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''ok'' AND run_id IS NULL
                     AND statement = ''ALTER TABLE `t`.`events` DROP PARTITION `p20261110`, `p20261111`, `p20261112`, `p20261113`''', '1',
                  'logged as retention, outside a maintenance run');

-- nothing expired: no statement, no error
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.events'', ''2 day'', 0, NULL, 0)', 'run again');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'nothing to do');

-- keep the data: EXCHANGE into archive tables in another schema
CALL partman.drop_partition_time('t.events', '1 day', 1, 't_archive', 0);
CALL tap.has_table('t_archive', 'events_p20261114', 'archive table in the schema given');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.events_p20261114', '1', 'with the rows of the partition');
CALL tap.partitions_are('t', 'events', 'p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,pmax', 'partition gone from the table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '4', 'CREATE LIKE, REMOVE PARTITIONING, EXCHANGE, DROP');

-- NULL = configured values
UPDATE partman.part_config SET retention = '1 day', retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'events';
CALL tap.set_now('2026-11-17 12:00:00');
CALL partman.drop_partition_time('t.events', NULL, NULL, NULL, 0);
CALL tap.has_table('t_archive', 'events_p20261115', 'configured retention, keep_table and schema');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '4', 'the same four statements');
CALL tap.partitions_are('t', 'events', 'p20261116,p20261117,p20261118,p20261119,p20261120,pmax', 'only the expired one went');

-- p_keep_table 0 beats the configured 1
CALL tap.set_now('2026-11-18 12:00:00');
CALL partman.drop_partition_time('t.events', NULL, 0, NULL, 0);
CALL tap.hasnt_table('t_archive', 'events_p20261116', 'no archive table when p_keep_table is 0');
CALL tap.partitions_are('t', 'events', 'p20261117,p20261118,p20261119,p20261120,pmax', 'dropped');

-- p_retention_schema beats the configured one
CALL tap.set_now('2026-11-19 12:00:00');
CALL partman.drop_partition_time('t.events', NULL, NULL, 't', 0);
CALL tap.has_table('t', 'events_p20261117', 'archive table in the schema given');
CALL tap.hasnt_table('t_archive', 'events_p20261117', 'and not in the configured one');

-- the last partition before pmax stays, however old
CALL tap.set_now('2027-01-01 00:00:00');
CALL partman.drop_partition_time('t.events', '1 day', 0, NULL, 0);
CALL tap.partitions_are('t', 'events', 'p20261120,pmax', 'the newest partition is kept');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '1', 'with its row');

-- errors
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.events'', ''3 foo'', 0, NULL, 0)', '^partman: invalid time interval: 3 foo', 'bad retention');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.events'', ''1 day'', 1, ''nope'', 0)', '^partman: schema does not exist: nope', 'archive schema must exist');
CREATE TABLE t.o (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2}');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.o'', ''1000'', 0, NULL, 0)', '^partman: table is partitioned by id, use drop_partition_id', 'id table refused');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.nope'', ''1 day'', 0, NULL, 0)', '^partman: not managed: t.nope', 'unmanaged table refused');

CALL tap.finish();
