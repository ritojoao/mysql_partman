-- dump_partitioned_table_definition: the PARTITION BY clause, the create_partition call and the
-- UPDATE of the remaining configuration, in this order (kind, statement). Applied to a copy of the
-- table they give the same layout and the same part_config row.
CALL tap.plan(27);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);

CALL tap.lives_ok('CALL partman.dump_partitioned_table_definition(''t.events'')', 'dump runs');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '3', 'three statements');
CALL tap.query_is('SELECT GROUP_CONCAT(kind ORDER BY FIELD(kind, ''partition_by'', ''create_partition'', ''update_config''))
                     FROM partman.partman_result', 'partition_by,create_partition,update_config', 'kinds');
CALL tap.query_is('SELECT kind FROM partman.partman_result LIMIT 1', 'partition_by', 'the PARTITION BY clause comes first');
CALL tap.query_is('SELECT statement FROM partman.partman_result WHERE kind = ''partition_by''',
                  'PARTITION BY RANGE COLUMNS(`created_at`) (PARTITION `p20261110` VALUES LESS THAN (''2026-11-11 00:00:00''), PARTITION `p20261111` VALUES LESS THAN (''2026-11-12 00:00:00''), PARTITION `p20261112` VALUES LESS THAN (''2026-11-13 00:00:00''), PARTITION `p20261113` VALUES LESS THAN (''2026-11-14 00:00:00''), PARTITION `pmax` VALUES LESS THAN (MAXVALUE))',
                  'partition_by: bounds as stored');
CALL tap.query_is('SELECT statement FROM partman.partman_result WHERE kind = ''create_partition''',
                  'CALL partman.create_partition(''t.events'', ''created_at'', ''1 day'', ''{"premake": 3, "retention_keep_index": 1, "retention_keep_table": 1, "automatic_maintenance": 1, "infinite_time_partitions": 1}'');',
                  'create_partition: defaults spelled out');
CALL tap.query_is('SELECT statement FROM partman.partman_result WHERE kind = ''update_config''',
                  'UPDATE partman.part_config SET premake = 3, pmax_repair_max_rows = 100000, max_partitions_per_run = 100, lock_wait_timeout = 5, lock_retries = 3, lock_retry_sleep = 2, long_trx_threshold = 60, analyze_new_partition = NULL WHERE table_schema = ''t'' AND table_name = ''events'';',
                  'update_config');

-- round trip onto a copy of the table
CREATE TABLE t.events_copy LIKE t.events;
SET @by = (SELECT statement FROM partman.partman_result WHERE kind = 'partition_by');
SET @cp = REPLACE((SELECT statement FROM partman.partman_result WHERE kind = 'create_partition'), '''t.events''', '''t.events_copy''');
SET @up = REPLACE((SELECT statement FROM partman.partman_result WHERE kind = 'update_config'), '''events''', '''events_copy''');
CALL tap.lives_ok(CONCAT('ALTER TABLE t.events_copy ', @by), 'the PARTITION BY clause applies');
CALL tap.partitions_are('t', 'events_copy', 'p20261110,p20261111,p20261112,p20261113,pmax', 'same layout');
CALL tap.partition_bound_is('t', 'events_copy', 'p20261113', '''2026-11-14 00:00:00''', 'same bounds');
CALL tap.lives_ok(@cp, 'the create_partition call applies');
CALL tap.lives_ok(@up, 'the update applies');
CALL tap.query_is('SELECT COUNT(DISTINCT CONCAT_WS(''|'', control_column, control_type, partition_type, partition_interval, offset_id,
                     date_trunc_interval, premake, infinite_time_partitions, pmax_repair_max_rows, retention, retention_keep_table,
                     retention_keep_index, retention_schema, max_partitions_per_run, lock_wait_timeout, lock_retries, lock_retry_sleep,
                     long_trx_threshold, automatic_maintenance, maintenance_order, analyze_new_partition)) FROM partman.part_config',
                  '1', 'both part_config rows are the same');

-- a table with every option set
CREATE TABLE t.cfg (id BIGINT NOT NULL AUTO_INCREMENT, d DATE NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_partition('t.cfg', 'd', 'monthly', '{"premake": 2, "retention": "6 month", "retention_keep_table": 0, "retention_keep_index": 0,
  "retention_schema": "t_archive", "maintenance_order": 5, "infinite_time_partitions": 0, "automatic_maintenance": 0, "date_trunc_interval": "month"}');
UPDATE partman.part_config SET lock_wait_timeout = 9, pmax_repair_max_rows = 7, analyze_new_partition = 1, long_trx_threshold = 0
 WHERE table_name = 'cfg';
CALL partman.dump_partitioned_table_definition('t.cfg');
CALL tap.query_is('SELECT statement FROM partman.partman_result WHERE kind = ''create_partition''',
                  'CALL partman.create_partition(''t.cfg'', ''d'', ''1 month'', ''{"premake": 2, "retention": "6 month", "retention_schema": "t_archive", "maintenance_order": 5, "date_trunc_interval": "month", "retention_keep_index": 0, "retention_keep_table": 0, "automatic_maintenance": 0, "infinite_time_partitions": 0}'');', 'create_partition with every option set');
CALL tap.query_is('SELECT statement LIKE ''%analyze_new_partition = 1 WHERE%'' AND statement LIKE ''%lock_wait_timeout = 9%'' AND statement LIKE ''%pmax_repair_max_rows = 7%''
                     FROM partman.partman_result WHERE kind = ''update_config''', '1', 'update_config carries the changed values');
CREATE TABLE t.cfg_copy LIKE t.cfg;
SET @by = (SELECT statement FROM partman.partman_result WHERE kind = 'partition_by');
SET @cp = REPLACE((SELECT statement FROM partman.partman_result WHERE kind = 'create_partition'), '''t.cfg''', '''t.cfg_copy''');
SET @up = REPLACE((SELECT statement FROM partman.partman_result WHERE kind = 'update_config'), '''cfg''', '''cfg_copy''');
CALL tap.lives_ok(CONCAT('ALTER TABLE t.cfg_copy ', @by), 'clause applies (DATE bounds)');
CALL tap.lives_ok(@cp, 'create_partition with every option applies');
CALL tap.lives_ok(@up, 'update applies');
CALL tap.query_is('SELECT COUNT(DISTINCT CONCAT_WS(''|'', control_column, control_type, partition_type, partition_interval, offset_id,
                     date_trunc_interval, premake, infinite_time_partitions, pmax_repair_max_rows, retention, retention_keep_table,
                     retention_keep_index, retention_schema, max_partitions_per_run, lock_wait_timeout, lock_retries, lock_retry_sleep,
                     long_trx_threshold, automatic_maintenance, maintenance_order, analyze_new_partition)) FROM partman.part_config
                    WHERE table_name LIKE ''cfg%''', '1', 'rows equal with every option set');

-- id table with an offset
CREATE TABLE t.o (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2, "offset_id": 1}');
CALL partman.dump_partitioned_table_definition('t.o');
CALL tap.query_is('SELECT statement FROM partman.partman_result WHERE kind = ''partition_by''',
                  'PARTITION BY RANGE COLUMNS(`id`) (PARTITION `p1` VALUES LESS THAN (1001), PARTITION `p1001` VALUES LESS THAN (2001), PARTITION `p2001` VALUES LESS THAN (3001), PARTITION `pmax` VALUES LESS THAN (MAXVALUE))',
                  'id table: integer bounds');
CALL tap.query_is('SELECT statement LIKE ''CALL partman.create_partition(''''t.o'''', ''''id'''', ''''1000'''', %"offset_id": 1%'' FROM partman.partman_result WHERE kind = ''create_partition''',
                  '1', 'offset_id in the options');

-- premake 0 is not accepted by create_partition: dumped as 1 there, and as premake = 0 in update_config
UPDATE partman.part_config SET premake = 0 WHERE table_name = 'o';
CALL partman.dump_partitioned_table_definition('t.o');
CALL tap.query_is('SELECT statement LIKE ''%"premake": 1,%'' FROM partman.partman_result WHERE kind = ''create_partition''', '1', 'premake at least 1');
CALL tap.query_is('SELECT statement LIKE ''UPDATE partman.part_config SET premake = 0,%'' FROM partman.partman_result WHERE kind = ''update_config''', '1', 'update_config restores premake = 0');

-- a name that needs quoting
CREATE TABLE t.`odd name` (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_partition('t.odd name', 'd', '1 day', NULL);
CALL partman.dump_partitioned_table_definition('`t`.`odd name`');
CALL tap.query_is('SELECT statement LIKE ''CALL partman.create_partition(''''t.odd name'''', ''''d'''', ''''1 day'''', %'' FROM partman.partman_result WHERE kind = ''create_partition''',
                  '1', 'schema.table as a literal');

-- errors
CALL tap.throws_ok('CALL partman.dump_partitioned_table_definition(''t.nope'')', '^partman: not managed: t.nope', 'unmanaged table refused');
CALL tap.throws_ok('CALL partman.dump_partitioned_table_definition(NULL)', '^partman: not managed: NULL', 'NULL refused');
DROP TABLE t.o;
CALL tap.throws_ok('CALL partman.dump_partitioned_table_definition(''t.o'')', '^partman: table has no partitions: t.o', 'table gone');

CALL tap.finish();
