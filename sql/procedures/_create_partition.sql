DROP PROCEDURE IF EXISTS _create_partition;

DELIMITER $$

-- The logic behind create_partition and create_parent.
--   p_type         NULL = derive from the control column; 'time' or 'id' = must match it (create_parent)
--   p_min_premake  smallest accepted premake option (1 for create_partition, 0 for create_parent)
CREATE PROCEDURE _create_partition(IN p_table VARCHAR(130), IN p_column VARCHAR(64), IN p_type VARCHAR(8),
                                   IN p_interval VARCHAR(32), IN p_options JSON, IN p_min_premake INT)
BEGIN
  DECLARE v_schema, v_table, v_col, v_method, v_last_name, v_trunc, v_rschema VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_coltype, v_tz VARCHAR(64);
  DECLARE v_pm VARCHAR(32) DEFAULT 'range_columns';
  DECLARE v_epoch VARCHAR(16) DEFAULT 'none';
  DECLARE v_cap, v_need DECIMAL(30, 0);
  DECLARE v_by VARCHAR(200);
  DECLARE v_type VARCHAR(8);
  DECLARE v_unit, v_runit VARCHAR(8);
  DECLARE v_norm, v_retention VARCHAR(32);
  DECLARE v_expr, v_last_desc, v_fq, v_list, v_sql, v_msg, v_txt TEXT;
  DECLARE v_keys, v_val JSON;
  DECLARE v_key VARCHAR(64);
  DECLARE v_jt VARCHAR(16);
  DECLARE v_premake INT DEFAULT COALESCE(CAST(_setting('default_premake') AS UNSIGNED), 4);
  DECLARE v_n, v_rn, v_k, v_i, v_nk, v_nparts, v_offset, v_start_i, v_order BIGINT;
  DECLARE v_i_first, v_i_cur, v_i_ref, v_i_target BIGINT;
  DECLARE v_id INT UNSIGNED;
  DECLARE v_ok, v_has_start BOOL DEFAULT FALSE;
  DECLARE v_auto, v_infinite, v_keep_table, v_keep_index TINYINT;
  DECLARE v_start_t, v_t_first, v_t_ref, v_t_target DATETIME;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;

  SET @partman_run_id = NULL;
  IF p_table IS NULL OR LOCATE('.', p_table) = 0 THEN
    CALL _fail('table must be schema-qualified, e.g. app.events');
  END IF;
  SET v_schema = REPLACE(SUBSTRING_INDEX(p_table, '.', 1), '`', ''),
      v_table = REPLACE(SUBSTRING(p_table, LOCATE('.', p_table) + 1), '`', '');
  IF p_type IS NOT NULL AND p_type NOT IN ('time', 'id') THEN
    CALL _fail('type must be ''time'' or ''id''');
  END IF;

  IF NOT EXISTS (SELECT 1 FROM information_schema.TABLES
                  WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND TABLE_TYPE = 'BASE TABLE') THEN
    CALL _fail(CONCAT('table not found: ', p_table));
  END IF;
  IF EXISTS (SELECT 1 FROM part_config WHERE table_schema = v_schema AND table_name = v_table) THEN
    CALL _fail(CONCAT('already managed: ', p_table));
  END IF;
  SELECT MAX(COLUMN_NAME), MAX(DATA_TYPE), MAX(COLUMN_TYPE) INTO v_col, v_ctype, v_coltype
    FROM information_schema.COLUMNS
   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND COLUMN_NAME = p_column;
  IF v_col IS NULL THEN
    CALL _fail(CONCAT('column not found: ', p_column));
  END IF;

  -- Option epoch: an integer column that holds a Unix time. It decides the type, so it is read first.
  IF p_options IS NOT NULL AND JSON_TYPE(p_options) = 'OBJECT' AND JSON_CONTAINS_PATH(p_options, 'one', '$.epoch') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.epoch'), v_jt = JSON_TYPE(v_val);
    IF v_jt = 'STRING' AND JSON_UNQUOTE(v_val) COLLATE utf8mb4_bin IN ('seconds', 'milliseconds', 'microseconds', 'nanoseconds') THEN
      SET v_epoch = JSON_UNQUOTE(v_val);
    ELSEIF NOT (v_jt = 'NULL' OR (v_jt = 'STRING' AND JSON_UNQUOTE(v_val) COLLATE utf8mb4_bin = 'none')) THEN
      CALL _fail('option epoch must be one of none, seconds, milliseconds, microseconds, nanoseconds');
    END IF;
  END IF;
  IF v_epoch <> 'none' AND v_ctype NOT IN ('tinyint', 'smallint', 'mediumint', 'int', 'bigint') THEN
    CALL _fail(CONCAT('option epoch needs an integer column, ', p_column, ' is ', v_ctype));
  END IF;

  -- The partition type follows from the column type.
  IF v_epoch <> 'none' THEN
    SET v_type = 'time', v_pm = 'range_int_epoch';
    -- every value up to the year 2100 must fit the column
    SET v_need = 4102444800 * _epoch_factor(v_epoch),
        v_cap = CASE v_ctype
                  WHEN 'tinyint'   THEN 127
                  WHEN 'smallint'  THEN 32767
                  WHEN 'mediumint' THEN 8388607
                  WHEN 'int'       THEN 2147483647
                  ELSE 9223372036854775807 END;
    IF v_coltype LIKE '%unsigned%' THEN
      SET v_cap = v_cap * 2 + 1;
    END IF;
    IF v_need > v_cap THEN
      CALL _fail(CONCAT('option epoch: ', v_epoch, ' values up to the year 2100 (', v_need, ') do not fit a ',
                        v_coltype, ' column; use a wider column or a coarser epoch'));
    END IF;
  ELSEIF v_ctype IN ('date', 'datetime') THEN
    SET v_type = 'time';
  ELSEIF v_ctype = 'timestamp' THEN
    -- RANGE COLUMNS does not accept TIMESTAMP: RANGE (UNIX_TIMESTAMP(col)) with integer bounds, which
    -- depend on the session time zone, so the zone is stored and maintenance uses it
    SET v_type = 'time', v_pm = 'range_unix_timestamp', v_tz = @@SESSION.time_zone;
  ELSEIF v_ctype IN ('tinyint', 'smallint', 'mediumint', 'int', 'bigint') THEN
    SET v_type = 'id';
  END IF;
  IF p_type = 'time' AND NOT (v_type <=> 'time') THEN
    CALL _fail('time partitioning needs a DATE or DATETIME column, or a TIMESTAMP column, or an integer column with the epoch option of create_partition');
  END IF;
  IF p_type = 'id' AND NOT (v_type <=> 'id') THEN
    CALL _fail('id partitioning needs an integer column');
  END IF;
  IF v_type IS NULL THEN
    CALL _fail(CONCAT('column type ', v_ctype, ' is not supported: use a DATE, DATETIME or TIMESTAMP column, or an integer column'));
  END IF;

  CALL _parse_interval(v_type, p_interval, v_n, v_unit);
  SET v_norm = IF(v_type = 'time', CONCAT(v_n, ' ', LOWER(v_unit)), p_interval);
  IF v_type = 'time' AND v_unit IN ('MINUTE', 'HOUR') THEN
    IF v_ctype = 'date' THEN
      CALL _fail(CONCAT('a DATE column cannot be partitioned by ', LOWER(v_unit), 's; use a DATETIME column'));
    END IF;
    IF 1440 MOD (v_n * IF(v_unit = 'HOUR', 60, 1)) <> 0 THEN
      CALL _fail(CONCAT('interval ', v_norm, ' must divide 1440 minutes (one day) evenly'));
    END IF;
  END IF;

  -- Options: key names first, then each value.
  IF p_options IS NOT NULL THEN
    IF JSON_TYPE(p_options) <> 'OBJECT' THEN
      CALL _fail('options must be a JSON object');
    END IF;
    SET v_keys = JSON_KEYS(p_options), v_nk = JSON_LENGTH(v_keys), v_i = 0;
    WHILE v_i < v_nk DO
      SET v_key = JSON_UNQUOTE(JSON_EXTRACT(v_keys, CONCAT('$[', v_i, ']')));
      IF v_key COLLATE utf8mb4_bin IN ('pmax', 'allow_copy') THEN
        CALL _fail(CONCAT('option ', v_key, ' is not available in this version'));
      ELSEIF v_key COLLATE utf8mb4_bin NOT IN ('epoch', 'premake', 'start_partition', 'offset_id', 'date_trunc_interval', 'automatic_maintenance',
                           'infinite_time_partitions', 'retention', 'retention_keep_table', 'retention_keep_index',
                           'retention_schema', 'maintenance_order') THEN
        CALL _fail(CONCAT('unknown option ', LEFT(v_key, 40)));
      END IF;
      SET v_i = v_i + 1;
    END WHILE;
  END IF;

  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.premake') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.premake');
    IF JSON_TYPE(v_val) <> 'INTEGER' OR CAST(v_val AS SIGNED) < p_min_premake OR CAST(v_val AS SIGNED) > 8000 THEN
      CALL _fail(CONCAT('option premake must be an integer between ', p_min_premake, ' and 8000'));
    END IF;
    SET v_premake = CAST(v_val AS SIGNED);
  END IF;
  IF v_premake < p_min_premake THEN
    SET v_premake = p_min_premake;
  END IF;

  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.start_partition') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.start_partition'), v_jt = JSON_TYPE(v_val);
    IF v_type = 'time' THEN
      SET v_txt = IF(v_jt = 'STRING', JSON_UNQUOTE(v_val), NULL);
      IF v_txt IS NULL OR v_txt NOT REGEXP '^[0-9]{4}-[0-9]{2}-[0-9]{2}( [0-9]{2}:[0-9]{2}:[0-9]{2})?$' THEN
        CALL _fail('option start_partition must be a date or datetime string, e.g. ''2026-11-01 00:00:00''');
      END IF;
      BEGIN
        -- Strict mode raises on a day that does not exist, 2026-02-30.
        DECLARE EXIT HANDLER FOR SQLEXCEPTION
          CALL _fail('option start_partition is not a valid date between 1970-01-01 and 2999-12-31');
        SET v_start_t = CAST(v_txt AS DATETIME);
      END;
      IF v_start_t IS NULL OR v_start_t < '1970-01-01 00:00:00' OR v_start_t > '2999-12-31 23:59:59' THEN
        CALL _fail('option start_partition is not a valid date between 1970-01-01 and 2999-12-31');
      END IF;
    ELSE
      IF v_jt <> 'INTEGER' THEN
        CALL _fail('option start_partition must be an integer for id partitioning');
      END IF;
      SET v_start_i = CAST(v_val AS SIGNED);
    END IF;
    SET v_has_start = TRUE;
  END IF;

  SET v_offset = 0;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.offset_id') THEN
    IF v_type <> 'id' THEN
      CALL _fail('option offset_id is only for id partitioning');
    END IF;
    SET v_val = JSON_EXTRACT(p_options, '$.offset_id');
    IF JSON_TYPE(v_val) <> 'INTEGER' OR CAST(v_val AS SIGNED) < 0 OR CAST(v_val AS SIGNED) >= v_n THEN
      CALL _fail(CONCAT('option offset_id must be an integer from 0 to ', v_n - 1, ' (less than the interval)'));
    END IF;
    SET v_offset = CAST(v_val AS SIGNED);
  END IF;

  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.date_trunc_interval') THEN
    IF v_type <> 'time' THEN
      CALL _fail('option date_trunc_interval is only for time partitioning');
    END IF;
    SET v_val = JSON_EXTRACT(p_options, '$.date_trunc_interval');
    SET v_trunc = IF(JSON_TYPE(v_val) = 'STRING', LOWER(LEFT(JSON_UNQUOTE(v_val), 16)), NULL);
    IF v_trunc IS NULL OR v_trunc NOT IN ('day', 'week', 'month', 'quarter', 'year') THEN
      CALL _fail('option date_trunc_interval must be one of day, week, month, quarter, year');
    END IF;
    SET v_trunc = UPPER(v_trunc);
    -- The rank of a unit is its position in this list.
    IF LOCATE(v_trunc, 'MINUTE HOUR DAY WEEK MONTH QUARTER YEAR') < LOCATE(v_unit, 'MINUTE HOUR DAY WEEK MONTH QUARTER YEAR') THEN
      CALL _fail(CONCAT('option date_trunc_interval ', LOWER(v_trunc), ' is finer than the interval unit ', LOWER(v_unit)));
    END IF;
  END IF;

  CALL _option_bool(p_options, 'automatic_maintenance', 1, TRUE, v_auto);
  CALL _option_bool(p_options, 'infinite_time_partitions', 1, FALSE, v_infinite);
  CALL _option_bool(p_options, 'retention_keep_table', 1, FALSE, v_keep_table);
  CALL _option_bool(p_options, 'retention_keep_index', 1, FALSE, v_keep_index);

  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.retention') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.retention'), v_jt = JSON_TYPE(v_val);
    IF v_jt <> 'NULL' THEN
      IF v_type = 'time' THEN
        IF v_jt <> 'STRING' THEN
          CALL _fail('option retention must be an interval string, e.g. ''90 day''');
        END IF;
        BEGIN
          DECLARE EXIT HANDLER FOR SQLSTATE '45000'
          BEGIN
            GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT;
            CALL _fail(CONCAT('option retention: ', REPLACE(v_msg, 'partman: ', '')));
          END;
          CALL _parse_interval('time', JSON_UNQUOTE(v_val), v_rn, v_runit);
        END;
        SET v_retention = CONCAT(v_rn, ' ', LOWER(v_runit));
      ELSE
        IF v_jt NOT IN ('INTEGER', 'STRING') OR JSON_UNQUOTE(v_val) NOT REGEXP '^[1-9][0-9]{0,17}$' THEN
          CALL _fail('option retention must be a positive integer for id partitioning');
        END IF;
        SET v_retention = JSON_UNQUOTE(v_val);
      END IF;
    END IF;
  END IF;

  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.retention_schema') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.retention_schema'), v_jt = JSON_TYPE(v_val);
    IF v_jt <> 'NULL' THEN
      IF v_jt <> 'STRING' OR CHAR_LENGTH(JSON_UNQUOTE(v_val)) NOT BETWEEN 1 AND 64 THEN
        CALL _fail('option retention_schema must be a schema name of 1 to 64 characters');
      END IF;
      SET v_rschema = JSON_UNQUOTE(v_val);
      IF NOT EXISTS (SELECT 1 FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = v_rschema) THEN
        CALL _fail(CONCAT('option retention_schema: schema not found: ', v_rschema));
      END IF;
    END IF;
  END IF;

  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.maintenance_order') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.maintenance_order'), v_jt = JSON_TYPE(v_val);
    IF v_jt = 'INTEGER' AND CAST(v_val AS SIGNED) BETWEEN -2147483648 AND 2147483647 THEN
      SET v_order = CAST(v_val AS SIGNED);
    ELSEIF v_jt <> 'NULL' THEN
      CALL _fail('option maintenance_order must be a 32-bit integer or null');
    END IF;
  END IF;

  IF EXISTS (SELECT 1 FROM information_schema.REFERENTIAL_CONSTRAINTS
              WHERE (CONSTRAINT_SCHEMA = v_schema AND TABLE_NAME = v_table)
                 OR (UNIQUE_CONSTRAINT_SCHEMA = v_schema AND REFERENCED_TABLE_NAME = v_table)) THEN
    CALL _fail('partitioned tables cannot have foreign keys, and this table has or is referenced by one');
  END IF;

  SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table));
  SELECT MAX(PARTITION_METHOD), MAX(PARTITION_EXPRESSION) INTO v_method, v_expr
    FROM information_schema.PARTITIONS
   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL;

  IF v_method IS NULL THEN
    -- Unpartitioned: must be empty, so PARTITION BY copies nothing.
    SET @partman_rows = NULL;
    SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_rows FROM (SELECT 1 FROM ', v_fq, ' LIMIT 1) AS t');
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
    IF @partman_rows > 0 THEN
      CALL _fail('table is not empty; partitioning existing data is not supported yet');
    END IF;

    -- First boundary, then everything up to the target maintenance would use: premake periods past the
    -- one holding NOW() (time) or id 0 (id), or past the first partition when that is later.
    SET v_k = 0, v_list = '';
    IF v_type = 'time' THEN
      -- "now" is UTC for epoch tables, the session time zone for the others
      SET v_t_first = IF(v_trunc IS NOT NULL, _time_trunc(COALESCE(v_start_t, _time_now(v_pm)), v_trunc),
                                              _time_floor(COALESCE(v_start_t, _time_now(v_pm)), v_n, v_unit)),
          v_t_ref = GREATEST(v_t_first, _time_floor(_time_now(v_pm), v_n, v_unit)),
          v_t_target = _time_add(v_t_ref, (v_premake + 1) * v_n, v_unit);
      WHILE _time_add(v_t_first, v_k * v_n, v_unit) < v_t_target DO
        IF v_k >= 8191 THEN
          CALL _fail('more than 8191 partitions would be created; use a later start_partition or a longer interval');
        END IF;
        SET v_list = CONCAT(v_list, 'PARTITION ', _qi(_time_name(_time_add(v_t_first, v_k * v_n, v_unit), v_unit)),
                            ' VALUES LESS THAN (', _time_to_bound(_time_add(v_t_first, (v_k + 1) * v_n, v_unit), v_pm, v_epoch, v_ctype), '), ');
        SET v_k = v_k + 1;
      END WHILE;
    ELSE
      SET v_i_first = IF(v_has_start, v_offset + FLOOR((v_start_i - v_offset) / v_n) * v_n, v_offset),
          v_i_cur = v_offset + FLOOR((0 - v_offset) / v_n) * v_n,
          v_i_ref = GREATEST(v_i_first, v_i_cur),
          v_i_target = v_i_ref + (v_premake + 1) * v_n;
      WHILE v_i_first + v_k * v_n < v_i_target DO
        IF v_k >= 8191 THEN
          CALL _fail('more than 8191 partitions would be created; use a later start_partition or a longer interval');
        END IF;
        SET v_list = CONCAT(v_list, 'PARTITION ', _qi(CONCAT('p', v_i_first + v_k * v_n)),
                            ' VALUES LESS THAN (', v_i_first + (v_k + 1) * v_n, '), ');
        SET v_k = v_k + 1;
      END WHILE;
    END IF;

    INSERT INTO part_config (table_schema, table_name, control_column, control_type, partition_type,
                             partition_method, epoch, time_zone,
                             partition_interval, offset_id, date_trunc_interval, premake, infinite_time_partitions,
                             retention, retention_keep_table, retention_keep_index, retention_schema,
                             automatic_maintenance, maintenance_order)
    VALUES (v_schema, v_table, v_col, v_ctype, v_type, v_pm, v_epoch, v_tz,
            v_norm, v_offset, LOWER(v_trunc), v_premake, v_infinite,
            v_retention, v_keep_table, v_keep_index, v_rschema, v_auto, v_order);
    SET v_id = LAST_INSERT_ID();
    SET SESSION lock_wait_timeout = (SELECT lock_wait_timeout FROM part_config WHERE id = v_id);
    -- UNIX_TIMESTAMP of a TIMESTAMP(n) column is a DECIMAL, which partitioning refuses: FLOOR makes it an integer
    SET v_by = IF(v_pm = 'range_unix_timestamp',
                  CONCAT('RANGE (', IF(v_coltype LIKE 'timestamp(%', 'FLOOR(UNIX_TIMESTAMP(', 'UNIX_TIMESTAMP('), _qi(v_col),
                         IF(v_coltype LIKE 'timestamp(%', '))', ')'), ')'),
                  CONCAT('RANGE COLUMNS(', _qi(v_col), ')'));
    SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' PARTITION BY ', v_by, ' (', v_list,
                       'PARTITION pmax VALUES LESS THAN (MAXVALUE))');
    CALL _exec(v_id, 'create_parent', v_sql, FALSE, v_ok, v_msg);
    SET SESSION lock_wait_timeout = v_old_lwt;
    IF NOT v_ok THEN
      DELETE FROM part_config WHERE id = v_id;
      CALL _fail(v_msg);
    END IF;
  ELSE
    -- Already partitioned: adopt it if the layout is the one maintenance expects.
    IF v_has_start THEN
      CALL _fail('option start_partition cannot be used on a table that is already partitioned');
    END IF;
    IF v_pm <> 'range_columns' THEN
      CALL _fail(CONCAT('adopting a table that is already partitioned is not available in this version for ',
                        IF(v_pm = 'range_unix_timestamp', 'TIMESTAMP columns', 'the epoch option'),
                        '; create_partition needs an unpartitioned table'));
    END IF;
    IF v_method <> 'RANGE COLUMNS' OR REPLACE(v_expr, '`', '') <> v_col THEN
      CALL _fail(CONCAT('table must be partitioned by RANGE COLUMNS(', v_col, '), found ', v_method, '(', v_expr, ')'));
    END IF;
    SET v_nparts = (SELECT COUNT(*) FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL);
    SELECT PARTITION_NAME, PARTITION_DESCRIPTION INTO v_last_name, v_last_desc
      FROM information_schema.PARTITIONS
     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
     ORDER BY PARTITION_ORDINAL_POSITION DESC LIMIT 1;
    IF v_nparts < 2 OR v_last_name <> 'pmax' OR v_last_desc <> 'MAXVALUE' THEN
      CALL _fail('last partition must be pmax VALUES LESS THAN (MAXVALUE), after at least one other');
    END IF;

    INSERT INTO part_config (table_schema, table_name, control_column, control_type, partition_type,
                             partition_interval, offset_id, date_trunc_interval, premake, infinite_time_partitions,
                             retention, retention_keep_table, retention_keep_index, retention_schema,
                             automatic_maintenance, maintenance_order)
    VALUES (v_schema, v_table, v_col, v_ctype, v_type, v_norm, v_offset, LOWER(v_trunc), v_premake, v_infinite,
            v_retention, v_keep_table, v_keep_index, v_rschema, v_auto, v_order);
    SET v_id = LAST_INSERT_ID();
    CALL _log(v_id, 'create_parent', 'ok', NULL, 'adopted existing partition layout');
    CALL _maintain_one(v_id, NULL, FALSE);
    SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
  END IF;
END$$

DELIMITER ;
