DROP PROCEDURE IF EXISTS dump_partitioned_table_definition;

DELIMITER $$

-- Print what recreates the partitioning of a managed table elsewhere, for example on a restored copy.
-- Result set and partman.partman_result, three rows (kind, statement):
--   partition_by    PARTITION BY RANGE COLUMNS(`col`) (PARTITION `p` VALUES LESS THAN (...), ..., pmax)
--                   (TIMESTAMP, TO_DAYS, TO_SECONDS, YEAR tables: PARTITION BY RANGE (<the stored expression>) with
--                   integer bounds; LIST tables: PARTITION BY LIST COLUMNS(`col`) (PARTITION `p5` VALUES IN (5), ...))
--                   with the bounds as stored; append it to the CREATE TABLE or run it after ALTER TABLE <t>
--                   (a subpartitioned table: ... SUBPARTITION BY HASH(expr) SUBPARTITIONS n (...); the subpartitions
--                   take their default names, and DATA DIRECTORY of single partitions is not part of it)
--   create_partition  CALL partman.create_partition('schema.table', 'col', 'interval', '{options}');
--                   the options of the table, null ones left out (premake at least 1, as create_partition requires);
--                   no start_partition: run it on a table already carrying the PARTITION BY clause (the subpartitioning
--                   is read from the table, so it has no option here; partition_data_directory does)
--   update_config   UPDATE partman.part_config SET ... for what create_partition has no option for
--                   (premake, which restores a premake of 0 that create_partition refuses, pmax_repair_max_rows, max_partitions_per_run, lock_*, long_trx_threshold, analyze_new_partition,
--                   and time_zone for a TIMESTAMP table (a DATE or DATETIME table has it as an option): the zone the stored bounds were computed in)
-- Raises an error when the table is not managed or has no partitions.
CREATE PROCEDURE dump_partitioned_table_definition(IN p_table VARCHAR(261))
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_schema, v_table, v_col VARCHAR(64);
  DECLARE v_interval VARCHAR(32);
  DECLARE v_pm VARCHAR(32);
  DECLARE v_expr TEXT;
  DECLARE v_in TINYINT;
  DECLARE v_sm VARCHAR(8);
  DECLARE v_sx VARCHAR(255);
  DECLARE v_sn BIGINT;
  DECLARE v_clause, v_call, v_upd LONGTEXT;
  DECLARE v_opts JSON;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  SELECT table_schema, table_name, control_column, partition_interval, partition_method,
         sub_partition_method, sub_partition_expr, sub_partitions
    INTO v_schema, v_table, v_col, v_interval, v_pm, v_sm, v_sx, v_sn FROM part_config WHERE id = v_id;

  SET SESSION group_concat_max_len = 16777216;
  SET v_in = v_pm = 'list_columns';
  SET v_clause = (SELECT GROUP_CONCAT(CONCAT('PARTITION ', _qi(PARTITION_NAME), IF(v_in, ' VALUES IN (', ' VALUES LESS THAN ('),
                                             PARTITION_DESCRIPTION, ')')
                                      ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR ', ')
                    FROM information_schema.PARTITIONS
                   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
                     AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1));
  SET SESSION group_concat_max_len = v_old_gcml;
  IF v_clause IS NULL THEN
    CALL _fail(CONCAT('table has no partitions: ', p_table));
  END IF;
  -- the bounds are copied as MySQL stores them (integers for TIMESTAMP and epoch tables)
  -- a TIMESTAMP table keeps the expression MySQL stores: UNIX_TIMESTAMP(`col`), FLOOR(...) around it for TIMESTAMP(n)
  SET v_expr = (SELECT MAX(PARTITION_EXPRESSION) FROM information_schema.PARTITIONS
                 WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL);
  -- MySQL stores the KEY column list of a table created under ANSI_QUOTES in double quotes, which a session
  -- without that mode reads as strings: print backticks ("" is a quote inside a name, ` must be doubled)
  IF v_sm = 'key' AND LEFT(v_sx, 1) = '"' THEN
    SET v_sx = REPLACE(REPLACE(REPLACE(REPLACE(v_sx, '`', '``'), '""', CHAR(1 USING utf8mb4)), '"', '`'),
                       CHAR(1 USING utf8mb4), '"');
  END IF;
  SET v_clause = CONCAT('PARTITION BY ',
                        CASE WHEN v_pm = 'range_unix_timestamp'
                               THEN CONCAT('RANGE (', COALESCE(v_expr, CONCAT('UNIX_TIMESTAMP(', _qi(v_col), ')')), ')')
                             WHEN v_pm IN ('range_to_days', 'range_to_seconds', 'range_year')
                               THEN CONCAT('RANGE (', v_expr, ')')
                             WHEN v_in THEN CONCAT('LIST COLUMNS(', _qi(v_col), ')')
                             ELSE CONCAT('RANGE COLUMNS(', _qi(v_col), ')') END,
                        IF(v_sn IS NULL, '', CONCAT(' SUBPARTITION BY ', UPPER(v_sm), '(', COALESCE(v_sx, ''), ') SUBPARTITIONS ', v_sn)),
                        ' (', v_clause, ')');

  -- JSON_MERGE_PATCH drops the keys whose value is null, which leaves the options that are set
  -- The keys are listed in the order MySQL stores them (shorter key first, then bytewise), so that MariaDB, which
  -- keeps the order of JSON_OBJECT, prints the same text.
  SELECT JSON_MERGE_PATCH('{}', JSON_OBJECT(
           'list', IF(partition_method = 'list_columns', JSON_EXTRACT('true', '$'), NULL),
           'pmax', IF(has_pmax = 1 OR partition_method = 'list_columns', NULL, JSON_EXTRACT('false', '$')),
           'uuid', CASE partition_method WHEN 'range_columns_uuid7' THEN 'v7' WHEN 'range_columns_uuid7_text' THEN 'v7' WHEN 'range_columns_uuid1' THEN 'v1' END,
           'epoch', IF(epoch = 'none' OR epoch LIKE 'text\_%', NULL, epoch),
           'premake', GREATEST(premake, 1),
           'offset_id', IF(partition_type = 'id', offset_id, NULL),
           'retention', retention,
           'time_zone', IF(partition_method = 'range_unix_timestamp', NULL, time_zone),
           'text_format', IF(partition_method = 'range_columns_text', SUBSTRING(epoch, 6), NULL),
           'time_decoder', time_decoder,
           'time_encoder', time_encoder,
           'datetime_string', datetime_string,
           'retention_schema', retention_schema,
           'maintenance_order', maintenance_order,
           'date_trunc_interval', date_trunc_interval,
           'retention_keep_index', retention_keep_index,
           'retention_keep_table', retention_keep_table,
           'automatic_maintenance', automatic_maintenance,
           'infinite_time_partitions', infinite_time_partitions,
           'partition_data_directory', partition_data_directory)),
         CONCAT('UPDATE partman.part_config SET premake = ', premake,
                ', pmax_repair_max_rows = ', pmax_repair_max_rows,
                ', max_partitions_per_run = ', max_partitions_per_run,
                ', lock_wait_timeout = ', lock_wait_timeout,
                ', lock_retries = ', lock_retries,
                ', lock_retry_sleep = ', lock_retry_sleep,
                ', long_trx_threshold = ', long_trx_threshold,
                ', analyze_new_partition = ', COALESCE(analyze_new_partition, 'NULL'),
                IF(partition_method = 'range_unix_timestamp', CONCAT(', time_zone = ', QUOTE(time_zone)), ''),
                ' WHERE table_schema = ', QUOTE(table_schema), ' AND table_name = ', QUOTE(table_name), ';')
    INTO v_opts, v_upd
    FROM part_config WHERE id = v_id;
  SET v_call = CONCAT('CALL partman.create_partition(', QUOTE(IF(LOCATE('.', v_schema) = 0 AND LOCATE('`', v_schema) = 0 AND LOCATE('.', v_table) = 0 AND LOCATE('`', v_table) = 0,
                           CONCAT(v_schema, '.', v_table), CONCAT(_qi(v_schema), '.', _qi(v_table)))), ', ',
                      QUOTE(v_col), ', ', QUOTE(v_interval), ', ', QUOTE(CAST(v_opts AS CHAR)), ');');

  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    kind      VARCHAR(20) NOT NULL,
    statement LONGTEXT NOT NULL
  );
  INSERT INTO partman_result VALUES ('partition_by', v_clause), ('create_partition', v_call),
                                    ('update_config', v_upd);
  CALL _emit_result(NULL);
END$$

DELIMITER ;
