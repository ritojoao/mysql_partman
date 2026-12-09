-- API surface snapshot: the public routines, views and tables of the partman schema, with parameter names and
-- modes (no data types: they print differently on MariaDB) and column names. A change of any of them fails here.
-- An intended change updates this file in the same commit; see docs/api_stability.md. Internal routines (names
-- starting with an underscore) are not checked.
CALL tap.plan(55);
SET SESSION group_concat_max_len = 1000000;

-- routines
CALL tap.query_is('SELECT GROUP_CONCAT(ROUTINE_NAME ORDER BY BINARY ROUTINE_NAME SEPARATOR '','') FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = ''partman'' AND LEFT(ROUTINE_NAME, 1) <> ''_''',
                  'check_default,check_unique,config_cleanup,convert_cutover,convert_verify,create_parent,create_partition,create_partition_id,create_partition_time,drop_partition,drop_partition_id,drop_partition_time,dump_partitioned_table_definition,export_partition,export_pending,maintenance_event_definition,partition_data_async,partition_data_async_cancel,partition_data_async_run,partition_data_proc,partition_gap_fill,record_export,restore_partition,run_analyze,run_maintenance,run_maintenance_proc,run_maintenance_schema,run_maintenance_table,show_partition_info,show_partition_name,show_partitions,throttle_clear,throttle_set,throttle_status,undo_partition,undo_partition_proc,version', 'public routines');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''check_default'' AND ORDINAL_POSITION > 0',
                  'IN p_exact_count', 'parameters of check_default');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''check_unique'' AND ORDINAL_POSITION > 0',
                  'IN p_table', 'parameters of check_unique');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''config_cleanup'' AND ORDINAL_POSITION > 0',
                  'IN p_table', 'parameters of config_cleanup');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''convert_cutover'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_new, IN p_options', 'parameters of convert_cutover');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''convert_verify'' AND ORDINAL_POSITION > 0',
                  'IN p_source, IN p_new, IN p_options', 'parameters of convert_verify');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''create_parent'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_column, IN p_type, IN p_interval, IN p_premake', 'parameters of create_parent');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''create_partition'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_control, IN p_interval, IN p_options', 'parameters of create_partition');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''create_partition_id'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_until', 'parameters of create_partition_id');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''create_partition_time'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_until', 'parameters of create_partition_time');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''drop_partition'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_options', 'parameters of drop_partition');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''drop_partition_id'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_retention, IN p_keep_table, IN p_retention_schema, IN p_dry_run', 'parameters of drop_partition_id');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''drop_partition_time'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_retention, IN p_keep_table, IN p_retention_schema, IN p_dry_run', 'parameters of drop_partition_time');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''dump_partitioned_table_definition'' AND ORDINAL_POSITION > 0',
                  'IN p_table', 'parameters of dump_partitioned_table_definition');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''export_partition'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_partition, IN p_options', 'parameters of export_partition');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''export_pending'' AND ORDINAL_POSITION > 0',
                  'IN p_table', 'parameters of export_pending');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''maintenance_event_definition'' AND ORDINAL_POSITION > 0',
                  'IN p_options', 'parameters of maintenance_event_definition');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''partition_data_async'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_options', 'parameters of partition_data_async');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''partition_data_async_cancel'' AND ORDINAL_POSITION > 0',
                  'IN p_job_id', 'parameters of partition_data_async_cancel');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''partition_data_async_run'' AND ORDINAL_POSITION > 0',
                  '', 'parameters of partition_data_async_run');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''partition_data_proc'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_source_table, IN p_options', 'parameters of partition_data_proc');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''partition_gap_fill'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_dry_run', 'parameters of partition_gap_fill');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''record_export'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_partition, IN p_options', 'parameters of record_export');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''run_analyze'' AND ORDINAL_POSITION > 0',
                  'IN p_table', 'parameters of run_analyze');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''restore_partition'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_partition, IN p_options', 'parameters of restore_partition');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''run_maintenance'' AND ORDINAL_POSITION > 0',
                  '', 'parameters of run_maintenance');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''run_maintenance_proc'' AND ORDINAL_POSITION > 0',
                  'IN p_wait, IN p_analyze', 'parameters of run_maintenance_proc');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''run_maintenance_schema'' AND ORDINAL_POSITION > 0',
                  'IN p_schema', 'parameters of run_maintenance_schema');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''run_maintenance_table'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_analyze, IN p_dry_run', 'parameters of run_maintenance_table');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''show_partition_info'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_partition', 'parameters of show_partition_info');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''show_partition_name'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_value', 'parameters of show_partition_name');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''show_partitions'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_order', 'parameters of show_partitions');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''throttle_clear'' AND ORDINAL_POSITION > 0',
                  '', 'parameters of throttle_clear');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''throttle_set'' AND ORDINAL_POSITION > 0',
                  'IN p_reason, IN p_seconds', 'parameters of throttle_set');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''throttle_status'' AND ORDINAL_POSITION > 0',
                  '', 'parameters of throttle_status');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''undo_partition'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_keep_config', 'parameters of undo_partition');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''undo_partition_proc'' AND ORDINAL_POSITION > 0',
                  'IN p_table, IN p_target_table, IN p_options', 'parameters of undo_partition_proc');
CALL tap.query_is('SELECT COALESCE(GROUP_CONCAT(CONCAT(COALESCE(PARAMETER_MODE, ''IN''), '' '', PARAMETER_NAME) ORDER BY ORDINAL_POSITION SEPARATOR '', ''), '''') FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA = ''partman'' AND SPECIFIC_NAME = ''version'' AND ORDINAL_POSITION > 0',
                  '', 'parameters of version');

-- views
CALL tap.query_is('SELECT GROUP_CONCAT(TABLE_NAME ORDER BY TABLE_NAME SEPARATOR '','') FROM information_schema.VIEWS WHERE TABLE_SCHEMA = ''partman''',
                  'partitions,status', 'views');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION SEPARATOR '','') FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''partitions''',
                  'table_schema,table_name,position,partition_name,lower_bound,upper_bound,table_rows,data_bytes,index_bytes,is_pmax', 'columns of view partitions');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION SEPARATOR '','') FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''status''',
                  'table_schema,table_name,partitions,premade,premake,pmax_rows_estimate,oldest_partition,newest_partition,maintenance_last_run,seconds_since_last_run,last_status,errors_24h,alerts_24h,partitions_left,event_scheduler', 'columns of view status');

-- tables
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION SEPARATOR '','') FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''part_config''',
                  'id,table_schema,table_name,control_column,control_type,partition_type,partition_method,partition_interval,epoch,offset_id,date_trunc_interval,has_pmax,time_zone,premake,infinite_time_partitions,pmax_repair_max_rows,retention,retention_keep_table,retention_keep_index,retention_schema,max_partitions_per_run,lock_wait_timeout,lock_retries,lock_retry_sleep,long_trx_threshold,automatic_maintenance,maintenance_order,analyze_new_partition,maintenance_last_run,undo_in_progress,partition_data_in_progress,partition_data_position,sub_partition_method,sub_partition_expr,sub_partitions,partition_data_directory,datetime_string,time_encoder,time_decoder,created_at,export_target,export_format,export_warm_retention', 'columns of part_config');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION SEPARATOR '','') FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''part_log''',
                  'id,logged_at,config_id,table_schema,table_name,action,status,statement,message,run_id', 'columns of part_log');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION SEPARATOR '','') FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''part_settings''',
                  'name,value,description', 'columns of part_settings');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION SEPARATOR '','') FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''part_async_queue''',
                  'id,table_schema,table_name,options,status,requested_at,started_at,finished_at,runs,resumes,message', 'columns of part_async_queue');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION SEPARATOR '','') FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''part_throttle''',
                  'id,reason,set_at,expires_at,set_by', 'columns of part_throttle');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION SEPARATOR '','') FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''part_export''',
                  'id,parent_schema,parent_table,partition_name,archive_schema,archive_table,target_uri,format,rows_table,rows_exported,status,error,started_at,finished_at', 'columns of part_export');

-- flag arguments other than 0, 1 or NULL are refused before anything changes
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.flags (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.flags', 'created_at', 'time', '1 day', 2);
CALL tap.throws_ok('CALL partman.undo_partition(''t.flags'', 2)', '^partman: keep_config must be 0, 1 or NULL$', 'undo_partition p_keep_config = 2 refused');
CALL tap.query_is('SELECT COUNT(*) > 1 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''flags'' AND PARTITION_NAME IS NOT NULL',
                  '1', 'undo_partition refused: the table is still partitioned');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''flags''',
                  '1', 'undo_partition refused: the part_config row is still there');
CALL tap.throws_ok('CALL partman.check_default(2)', '^partman: exact_count must be 0, 1 or NULL$', 'check_default p_exact_count = 2 refused');
CALL tap.throws_ok('CALL partman.run_maintenance_table(''t.flags'', 0, 2)', '^partman: dry_run must be 0, 1 or NULL$', 'run_maintenance_table p_dry_run = 2 refused');
CALL tap.throws_ok('CALL partman.partition_gap_fill(''t.flags'', -1)', '^partman: dry_run must be 0, 1 or NULL$', 'partition_gap_fill p_dry_run = -1 refused');

-- default_premake = 0: create_parent keeps 0 ahead, create_partition raises it to its minimum of 1
CREATE TABLE t.pm0a (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.pm0b (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
UPDATE partman.part_settings SET value = '0' WHERE name = 'default_premake';
CALL partman.create_parent('t.pm0a', 'created_at', 'time', '1 day', NULL);
CALL tap.query_is('SELECT premake FROM partman.part_config WHERE table_name = ''pm0a''', '0', 'default_premake 0: create_parent keeps 0 ahead');
CALL partman.create_partition('t.pm0b', 'created_at', '1 day', NULL);
CALL tap.query_is('SELECT premake FROM partman.part_config WHERE table_name = ''pm0b''', '1', 'default_premake 0: create_partition raises it to 1');
UPDATE partman.part_settings SET value = '4' WHERE name = 'default_premake';

CALL tap.finish();
