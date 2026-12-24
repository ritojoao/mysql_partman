DROP PROCEDURE IF EXISTS _create_partition;

DELIMITER $$

-- The logic behind create_partition and create_parent. Layouts: RANGE COLUMNS (DATE, DATETIME, integer id),
-- RANGE (UNIX_TIMESTAMP) for TIMESTAMP, RANGE COLUMNS on an integer epoch (option epoch), RANGE COLUMNS on a
-- BINARY(16) UUIDv7 (option uuid), LIST COLUMNS for ids with interval 1 (option list); with or without a
-- MAXVALUE partition (option pmax). An already partitioned table is adopted when its expression is one of those
-- or RANGE (TO_DAYS|TO_SECONDS|YEAR(col)).
--   p_type         NULL = derive from the control column; 'time' or 'id' = must match it (create_parent)
--   p_min_premake  smallest accepted premake option (1 for create_partition, 0 for create_parent)
CREATE PROCEDURE _create_partition(IN p_table VARCHAR(261), IN p_column VARCHAR(64), IN p_type VARCHAR(8),
                                   IN p_interval VARCHAR(32), IN p_options JSON, IN p_min_premake INT)
main: BEGIN
  DECLARE v_schema, v_table, v_col, v_method, v_last_name, v_trunc, v_rschema, v_engine VARCHAR(64);
  DECLARE v_badkey VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_coltype, v_tz VARCHAR(64);
  DECLARE v_pm VARCHAR(32) DEFAULT 'range_columns';
  DECLARE v_apm VARCHAR(32);
  DECLARE v_ne, v_nc VARCHAR(400);
  DECLARE v_uuid VARCHAR(8);
  DECLARE v_collation VARCHAR(64);
  DECLARE v_haspmax, v_list_opt TINYINT DEFAULT 1;
  DECLARE v_badn BIGINT;
  DECLARE v_epoch VARCHAR(16) DEFAULT 'none';
  DECLARE v_cap, v_need DECIMAL(30, 0);
  DECLARE v_by VARCHAR(200);
  DECLARE v_type VARCHAR(8);
  DECLARE v_unit, v_runit VARCHAR(8);
  DECLARE v_norm, v_retention VARCHAR(32);
  DECLARE v_expr, v_last_desc, v_fq, v_msg, v_txt TEXT;
  DECLARE v_list, v_sql LONGTEXT;
  DECLARE v_keys, v_val JSON;
  DECLARE v_key VARCHAR(64);
  DECLARE v_jt VARCHAR(16);
  DECLARE v_premake INT DEFAULT IF(_setting('default_premake') REGEXP '^[0-9]{1,9}$', LEAST(CAST(_setting('default_premake') AS UNSIGNED), 8000), 4);
  DECLARE v_n, v_rn, v_k, v_i, v_nk, v_nparts, v_offset, v_start_i, v_order BIGINT;
  DECLARE v_i_first, v_i_cur, v_i_ref, v_i_target BIGINT;
  DECLARE v_allow_copy TINYINT DEFAULT 0;
  DECLARE v_dry TINYINT DEFAULT 0;
  DECLARE v_clause LONGTEXT;
  DECLARE v_copy BOOL DEFAULT FALSE;
  DECLARE v_min_t, v_max_t DATETIME;
  DECLARE v_min_i, v_max_i BIGINT;
  DECLARE v_qcol VARCHAR(140);
  DECLARE v_id INT UNSIGNED;
  DECLARE v_ok, v_has_start BOOL DEFAULT FALSE;
  DECLARE v_auto, v_infinite, v_keep_table, v_keep_index TINYINT;
  DECLARE v_start_t, v_t_first, v_t_ref, v_t_target, v_t_lo, v_t_hi DATETIME;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;
  DECLARE v_nullable VARCHAR(3);
  DECLARE v_sm VARCHAR(8);
  DECLARE v_sx, v_dd VARCHAR(255);
  DECLARE v_dts VARCHAR(32);
  DECLARE v_tf VARCHAR(16);
  DECLARE v_tw, v_tlen BIGINT;
  DECLARE v_enc, v_dec VARCHAR(140);
  DECLARE v_b_lo, v_b_hi VARCHAR(40);

  DECLARE v_sn BIGINT;
  DECLARE v_kt_set TINYINT DEFAULT 0;
  DECLARE v_now DATETIME;
  -- a failure must not leave the caller's session with the values maintenance sets
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
    RESIGNAL;
  END;

  SET @partman_run_id = NULL;
  CALL _split_name(p_table, v_schema, v_table);
  IF v_schema IS NULL THEN
    CALL _fail('table must be schema-qualified, e.g. app.events');
  END IF;
  IF p_type IS NOT NULL AND p_type NOT IN ('time', 'id') THEN
    CALL _fail('type must be ''time'' or ''id''');
  END IF;
  -- MariaDB does not validate a JSON parameter, and JSON_CONTAINS_PATH gives NULL for text it cannot parse: every
  -- option, dry_run included, would be skipped
  IF p_options IS NOT NULL AND COALESCE(JSON_VALID(p_options), 0) = 0 THEN
    CALL _fail('options must be a JSON object');
  END IF;

  IF NOT EXISTS (SELECT 1 FROM information_schema.TABLES
                  WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND TABLE_TYPE IN ('BASE TABLE', 'SYSTEM VERSIONED')) THEN
    CALL _fail(CONCAT('table not found: ', p_table));
  END IF;
  IF EXISTS (SELECT 1 FROM part_config WHERE table_schema = v_schema AND table_name = v_table) THEN
    CALL _fail(CONCAT('already managed: ', p_table));
  END IF;
  -- MariaDB also partitions MyISAM and Aria, which copy and move rows without transactions
  SELECT MAX(ENGINE) INTO v_engine FROM information_schema.TABLES WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table;
  IF v_engine <> 'InnoDB' THEN
    CALL _fail(CONCAT('table must be InnoDB, engine is ', v_engine));
  END IF;
  SELECT MAX(COLUMN_NAME), MAX(DATA_TYPE), MAX(COLUMN_TYPE), MAX(IS_NULLABLE) INTO v_col, v_ctype, v_coltype, v_nullable
    FROM information_schema.COLUMNS
   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND COLUMN_NAME = p_column;
  IF v_col IS NULL THEN
    CALL _fail(CONCAT('column not found: ', p_column));
  END IF;
  -- NULL sorts below every bound: such rows land in the lowest partition and retention would remove them
  IF v_nullable = 'YES' THEN
    CALL _fail(CONCAT(LEFT(p_column, 40), ' is nullable; the control column must be NOT NULL'));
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
  -- Option text_format: a CHAR or VARCHAR column that holds a time as fixed-width text. It decides the type too.
  IF p_options IS NOT NULL AND JSON_TYPE(p_options) = 'OBJECT' AND JSON_CONTAINS_PATH(p_options, 'one', '$.text_format') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.text_format'), v_jt = JSON_TYPE(v_val);
    IF v_jt = 'STRING' AND JSON_UNQUOTE(v_val) COLLATE utf8mb4_bin IN ('datetime', 'date', 'compact', 'iso8601', 'yyyymmdd') THEN
      SET v_tf = JSON_UNQUOTE(v_val);
    ELSEIF v_jt <> 'NULL' THEN
      CALL _fail('option text_format must be one of datetime, date, compact, iso8601, yyyymmdd');
    END IF;
  END IF;
  IF v_tf IS NOT NULL AND v_epoch <> 'none' THEN
    CALL _fail('options text_format, epoch and uuid are exclusive');
  END IF;
  IF v_epoch <> 'none' AND v_ctype NOT IN ('tinyint', 'smallint', 'mediumint', 'int', 'bigint') THEN
    CALL _fail(CONCAT('option epoch needs an integer column, ', p_column, ' is ', v_ctype));
  END IF;

  -- Option uuid: a BINARY(16) column that holds UUIDv7 values. It decides the type too.
  IF p_options IS NOT NULL AND JSON_TYPE(p_options) = 'OBJECT' AND JSON_CONTAINS_PATH(p_options, 'one', '$.uuid') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.uuid'), v_jt = JSON_TYPE(v_val);
    IF v_jt = 'STRING' AND JSON_UNQUOTE(v_val) COLLATE utf8mb4_bin IN ('v7', 'v1') THEN
      SET v_uuid = JSON_UNQUOTE(v_val);
    ELSEIF v_jt <> 'NULL' THEN
      CALL _fail('option uuid must be "v7" or "v1"');
    END IF;
  END IF;
  IF v_uuid IS NOT NULL AND v_epoch <> 'none' THEN
    CALL _fail('options uuid and epoch cannot be used together');
  END IF;
  IF v_tf IS NOT NULL AND v_uuid IS NOT NULL THEN
    CALL _fail('options text_format, epoch and uuid are exclusive');
  END IF;
  -- Options time_encoder and time_decoder: user functions 'schema.function' that map an instant to a bound and back
  -- (method range_columns_custom). They go together and are checked by _check_time_codec once the type is known.
  IF p_options IS NOT NULL AND JSON_TYPE(p_options) = 'OBJECT' AND JSON_CONTAINS_PATH(p_options, 'one', '$.time_encoder') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.time_encoder'), v_jt = JSON_TYPE(v_val);
    IF v_jt = 'STRING' THEN
      SET v_enc = JSON_UNQUOTE(v_val);
    ELSEIF v_jt <> 'NULL' THEN
      CALL _fail('option time_encoder must be a string schema.function');
    END IF;
  END IF;
  IF p_options IS NOT NULL AND JSON_TYPE(p_options) = 'OBJECT' AND JSON_CONTAINS_PATH(p_options, 'one', '$.time_decoder') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.time_decoder'), v_jt = JSON_TYPE(v_val);
    IF v_jt = 'STRING' THEN
      SET v_dec = JSON_UNQUOTE(v_val);
    ELSEIF v_jt <> 'NULL' THEN
      CALL _fail('option time_decoder must be a string schema.function');
    END IF;
  END IF;
  IF (v_enc IS NULL) <> (v_dec IS NULL) THEN
    CALL _fail('options time_encoder and time_decoder go together');
  END IF;
  IF v_enc IS NOT NULL AND (v_epoch <> 'none' OR v_tf IS NOT NULL OR v_uuid IS NOT NULL) THEN
    CALL _fail('options time_encoder, text_format, epoch and uuid are exclusive');
  END IF;
  IF v_enc IS NOT NULL AND v_ctype NOT IN ('tinyint', 'smallint', 'mediumint', 'int', 'bigint', 'char', 'varchar') THEN
    CALL _fail(CONCAT('option time_encoder needs an integer or CHAR/VARCHAR column, ', p_column, ' is ', v_ctype));
  END IF;

  IF v_uuid IS NOT NULL AND v_ctype IN ('char', 'varchar') THEN
    -- text layout: only v7, in lowercase canonical form (36 characters), on a case-insensitive collation
    IF v_uuid = 'v1' THEN
      CALL _fail('uuid v1 is only supported as BINARY(16) from UUID_TO_BIN(UUID(), 1)');
    END IF;
    SET v_tlen = (SELECT MAX(CHARACTER_MAXIMUM_LENGTH) FROM information_schema.COLUMNS
                   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND COLUMN_NAME = p_column);
    IF v_tlen < 36 THEN
      CALL _fail(CONCAT('option uuid needs a BINARY(16) column or a CHAR/VARCHAR of 36 characters or more, ', p_column, ' is ', v_coltype));
    END IF;
    SET v_collation = (SELECT MAX(COLLATION_NAME) FROM information_schema.COLUMNS
                        WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND COLUMN_NAME = p_column);
    IF v_collation LIKE '%\_bin' OR v_collation LIKE '%\_cs' THEN
      CALL _fail('uuid v7 on a text column needs a case-insensitive collation');
    END IF;
  ELSEIF v_uuid IS NOT NULL AND NOT (v_ctype = 'binary' AND v_coltype = 'binary(16)') THEN
    CALL _fail(CONCAT('option uuid needs a BINARY(16) column, ', p_column, ' is ', v_coltype));
  END IF;

  -- The partition type follows from the column type.
  IF v_enc IS NOT NULL THEN
    -- plain RANGE COLUMNS on the value the user function gives; bounds are the encoder of the boundary instant (UTC)
    CALL _check_time_codec(v_enc, v_dec, v_ctype, v_coltype);
    SET v_type = 'time', v_pm = 'range_columns_custom';
  ELSEIF v_uuid IS NOT NULL THEN
    -- experimental: bounds are the smallest UUID of the boundary instant, in UTC
    SET v_type = 'time',
        v_pm = IF(v_ctype IN ('char', 'varchar'), 'range_columns_uuid7_text',
                  IF(v_uuid = 'v1', 'range_columns_uuid1', 'range_columns_uuid7'));
  ELSEIF v_tf IS NOT NULL THEN
    -- plain RANGE COLUMNS on the string; the key text_<format> goes in part_config.epoch (see _text_format)
    IF v_ctype NOT IN ('char', 'varchar') THEN
      CALL _fail('option text_format needs a CHAR or VARCHAR column');
    END IF;
    SET v_tw = CASE v_tf WHEN 'datetime' THEN 19 WHEN 'date' THEN 10 WHEN 'compact' THEN 14 WHEN 'iso8601' THEN 19 ELSE 8 END;
    SET v_tlen = (SELECT MAX(CHARACTER_MAXIMUM_LENGTH) FROM information_schema.COLUMNS
                   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND COLUMN_NAME = p_column);
    IF v_tlen < v_tw THEN
      CALL _fail(CONCAT('column is shorter than text_format ', v_tf));
    END IF;
    SET v_type = 'time', v_pm = 'range_columns_text', v_epoch = CONCAT('text_', v_tf);
  ELSEIF v_epoch <> 'none' THEN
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
      -- worst case: 9 + 50 literal + 12 (epoch) + 15 (bigint unsigned) + 19 (value) = 105 characters, under the 128 of _fail
      CALL _fail(CONCAT('option epoch: ', v_epoch, ' needs a wider column than ',
                        -- MariaDB still reports the integer display width, int(11); MySQL 8 does not
                        IF(_server_flavor() = 'mariadb', REGEXP_REPLACE(v_coltype, '^([a-z]*int)[(][0-9]+[)]', '\\1'), v_coltype),
                        ' (value ', v_need, ')'));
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
    CALL _fail('time partitioning needs a DATE or DATETIME column (or TIMESTAMP, integer with epoch, BINARY(16) with uuid)');
  END IF;
  IF p_type = 'id' AND NOT (v_type <=> 'id') THEN
    CALL _fail('id partitioning needs an integer column');
  END IF;
  IF v_type IS NULL THEN
    CALL _fail(CONCAT('column type ', v_ctype, ' is not supported: use DATE, DATETIME or TIMESTAMP, integer, uuid, or CHAR/VARCHAR text_format'));
  END IF;

  CALL _parse_interval(v_type, p_interval, v_n, v_unit);
  SET v_norm = IF(v_type = 'time', CONCAT(v_n, ' ', LOWER(v_unit)), p_interval);
  IF v_type = 'time' AND v_unit IN ('SECOND', 'MINUTE', 'HOUR') THEN
    IF v_ctype = 'date' THEN
      CALL _fail(CONCAT('a DATE column cannot be partitioned by ', LOWER(v_unit), 's; use a DATETIME column'));
    END IF;
    IF v_tf IN ('date', 'yyyymmdd') THEN
      CALL _fail(CONCAT('text_format ', v_tf, ' cannot be partitioned by ', LOWER(v_unit), 's; use datetime, compact or iso8601'));
    END IF;
    IF v_unit = 'SECOND' THEN
      IF 86400 MOD v_n <> 0 THEN
        CALL _fail(CONCAT('interval ', v_norm, ' must divide 86400 seconds (one day) evenly'));
      END IF;
    ELSEIF 1440 MOD (v_n * IF(v_unit = 'HOUR', 60, 1)) <> 0 THEN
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
      IF v_key COLLATE utf8mb4_bin NOT IN ('allow_copy', 'dry_run', 'epoch','uuid', 'text_format', 'time_encoder', 'time_decoder', 'list', 'pmax', 'premake', 'start_partition', 'offset_id', 'date_trunc_interval', 'automatic_maintenance',
                           'infinite_time_partitions', 'retention', 'retention_keep_table', 'retention_keep_index',
                           'retention_schema', 'maintenance_order', 'sub_partition_method', 'sub_partition_expr', 'sub_partitions',
                           'partition_data_directory', 'datetime_string', 'time_zone') THEN
        CALL _fail(CONCAT('unknown option ', LEFT(v_key, 40)));
      END IF;
      SET v_i = v_i + 1;
    END WHILE;
  END IF;

  -- Option list: LIST COLUMNS, one partition per id, no catch-all. Option pmax: false = no MAXVALUE partition.
  CALL _option_bool(p_options, 'list', 0, FALSE, v_list_opt);
  CALL _option_bool(p_options, 'pmax', 1, FALSE, v_haspmax);
  CALL _option_bool(p_options, 'allow_copy', 0, FALSE, v_allow_copy);
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.dry_run')
     AND JSON_TYPE(JSON_EXTRACT(p_options, '$.dry_run')) <> 'BOOLEAN' THEN
    CALL _fail('option dry_run must be true or false');
  END IF;
  -- dry_run: validate, return the ALTER and the online tool lines, change nothing
  CALL _option_bool(p_options, 'dry_run', 0, FALSE, v_dry);
  IF v_list_opt THEN
    IF v_type <> 'id' OR v_n <> 1 THEN
      CALL _fail('option list needs an integer control column (id partitioning) and interval 1: one partition per id value');
    END IF;
    IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.pmax') AND v_haspmax = 1 THEN
      CALL _fail('option pmax cannot be true with option list: a LIST layout has no catch-all partition');
    END IF;
    SET v_pm = 'list_columns', v_haspmax = 0;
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
    IF LOCATE(v_trunc, 'SECOND MINUTE HOUR DAY WEEK MONTH QUARTER YEAR') < LOCATE(v_unit, 'SECOND MINUTE HOUR DAY WEEK MONTH QUARTER YEAR') THEN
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

  -- Options sub_partition_method, sub_partition_expr, sub_partitions: SUBPARTITION BY HASH(expr) | KEY(columns)
  -- SUBPARTITIONS n. All three or none. Not for a table that is already partitioned (checked below).
  IF p_options IS NOT NULL AND (JSON_CONTAINS_PATH(p_options, 'one', '$.sub_partition_method')
                             OR JSON_CONTAINS_PATH(p_options, 'one', '$.sub_partition_expr')
                             OR JSON_CONTAINS_PATH(p_options, 'one', '$.sub_partitions')) THEN
    SET v_val = JSON_EXTRACT(p_options, '$.sub_partition_method'), v_jt = JSON_TYPE(v_val);
    IF v_jt IS NULL OR v_jt <> 'STRING' OR LOWER(JSON_UNQUOTE(v_val)) NOT IN ('hash', 'key') THEN
      CALL _fail('option sub_partition_method must be "hash" or "key" (the only subpartitioning MySQL has)');
    END IF;
    SET v_sm = LOWER(JSON_UNQUOTE(v_val));
    SET v_val = JSON_EXTRACT(p_options, '$.sub_partition_expr'), v_jt = JSON_TYPE(v_val);
    IF v_jt IS NULL OR v_jt <> 'STRING' OR CHAR_LENGTH(TRIM(JSON_UNQUOTE(v_val))) NOT BETWEEN 1 AND 255 THEN
      CALL _fail('option sub_partition_expr must be a string: an expression for hash, column names for key');
    END IF;
    SET v_sx = TRIM(JSON_UNQUOTE(v_val));
    SET v_val = JSON_EXTRACT(p_options, '$.sub_partitions'), v_jt = JSON_TYPE(v_val);
    IF v_jt IS NULL OR v_jt <> 'INTEGER' OR CAST(v_val AS SIGNED) NOT BETWEEN 1 AND 1024 THEN
      CALL _fail('option sub_partitions must be an integer from 1 to 1024');
    END IF;
    SET v_sn = CAST(v_val AS SIGNED);
    IF v_sm = 'hash' THEN
      IF v_sx NOT REGEXP '^[A-Za-z0-9_ (),+*/%.`-]+$' THEN
        CALL _fail('option sub_partition_expr: only column names, numbers, operators and functions are accepted');
      END IF;
    ELSE
      -- a list of columns: each must exist, and is quoted
      SET v_list = '', v_i = 1;
      WHILE v_i <= CHAR_LENGTH(v_sx) - CHAR_LENGTH(REPLACE(v_sx, ',', '')) + 1 DO
        SET v_key = TRIM(BOTH '`' FROM TRIM(SUBSTRING_INDEX(SUBSTRING_INDEX(v_sx, ',', v_i), ',', -1)));
        IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                        WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND COLUMN_NAME = v_key) THEN
          CALL _fail(CONCAT('option sub_partition_expr: column not found: ', LEFT(v_key, 40)));
        END IF;
        SET v_list = CONCAT(v_list, IF(v_i > 1, ', ', ''), _qi(v_key)), v_i = v_i + 1;
      END WHILE;
      SET v_sx = v_list, v_list = '';
    END IF;
  END IF;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.partition_data_directory') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.partition_data_directory'), v_jt = JSON_TYPE(v_val);
    IF v_jt = 'STRING' AND CHAR_LENGTH(JSON_UNQUOTE(v_val)) BETWEEN 1 AND 255 THEN
      SET v_dd = JSON_UNQUOTE(v_val);
    ELSEIF v_jt <> 'NULL' THEN
      CALL _fail('option partition_data_directory must be an absolute directory path, or null');
    END IF;
  END IF;

  -- Option datetime_string: DATE_FORMAT pattern for the date part of time partition names. Only names change.
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.datetime_string') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.datetime_string'), v_jt = JSON_TYPE(v_val);
    IF v_jt <> 'NULL' THEN
      IF v_type <> 'time' THEN
        CALL _fail('option datetime_string needs time partitioning');
      END IF;
      IF v_jt <> 'STRING' THEN
        CALL _fail('option datetime_string must be a string');
      END IF;
      SET v_dts = JSON_UNQUOTE(v_val);
      IF CHAR_LENGTH(v_dts) NOT BETWEEN 2 AND 32 THEN
        CALL _fail('option datetime_string must have 2 to 32 characters');
      END IF;
      -- Case-sensitive: %M, %D, %h and %S are different MySQL tokens. A _bin collation is the portable way
      -- (REGEXP BINARY fails with ERROR 3995 on MySQL 8).
      IF NOT (CONVERT(v_dts USING utf8mb4) COLLATE utf8mb4_bin REGEXP '^(%[YmdHis]|_)+$') THEN
        CALL _fail('option datetime_string may only use %Y %m %d %H %i %s and _');
      END IF;
      IF LOCATE('%Y', v_dts) = 0 THEN
        CALL _fail('option datetime_string must include %Y');
      END IF;
      -- at least as fine as the interval unit, or two partitions would get the same name
      IF (v_unit IN ('QUARTER', 'MONTH', 'WEEK', 'DAY', 'HOUR', 'MINUTE', 'SECOND') AND LOCATE('%m', v_dts) = 0)
         OR (v_unit IN ('WEEK', 'DAY', 'HOUR', 'MINUTE', 'SECOND') AND LOCATE('%d', v_dts) = 0)
         OR (v_unit IN ('HOUR', 'MINUTE', 'SECOND') AND LOCATE('%H', v_dts) = 0)
         OR (v_unit IN ('MINUTE', 'SECOND') AND LOCATE('%i', v_dts) = 0)
         OR (v_unit = 'SECOND' AND LOCATE('%s', v_dts) = 0) THEN
        CALL _fail('option datetime_string is coarser than the interval: names would repeat');
      END IF;
    END IF;
  END IF;
  -- Option time_zone: the zone a DATE or DATETIME table keeps its bounds in (part_config.time_zone; maintenance
  -- switches the session to it with _tz_enter). Without it (NULL) the table follows the session of each call.
  -- A TIMESTAMP table always stores the session zone of this call, so the option is refused there.
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.time_zone') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.time_zone'), v_jt = JSON_TYPE(v_val);
    IF v_jt <> 'NULL' THEN
      IF v_ctype NOT IN ('date', 'datetime') THEN
        CALL _fail('option time_zone needs a DATE or DATETIME control column (a TIMESTAMP table keeps the session zone)');
      END IF;
      IF v_jt <> 'STRING' OR CHAR_LENGTH(JSON_UNQUOTE(v_val)) NOT BETWEEN 1 AND 64 THEN
        CALL _fail('option time_zone must be a string of 1 to 64 characters');
      END IF;
      SET v_tz = JSON_UNQUOTE(v_val);
      -- the server must accept the zone: try it on the session and put the old one back whatever happens
      BEGIN
        DECLARE v_prev_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
        DECLARE v_tz_bad TINYINT DEFAULT 0;
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET v_tz_bad = 1;
        SET SESSION time_zone = v_tz;
        IF CONVERT_TZ(NOW(), @@SESSION.time_zone, v_prev_tz) IS NULL THEN
          SET v_tz_bad = 1;
        END IF;
        SET SESSION time_zone = v_prev_tz;
        IF v_tz_bad THEN
          SET v_tz = NULL;
        END IF;
      END;
      IF v_tz IS NULL THEN
        CALL _fail(CONCAT('unknown time_zone ', LEFT(JSON_UNQUOTE(v_val), 30), ': use +hh:mm, or a name when the time zone tables are loaded'));
      END IF;
    END IF;
  END IF;
  SET v_kt_set = (p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.retention_keep_table'));
  IF v_sn IS NOT NULL THEN
    IF v_kt_set AND v_keep_table = 1 THEN
      CALL _fail('retention_keep_table needs EXCHANGE, which MySQL refuses on subpartitions; use false');
    END IF;
    SET v_keep_table = 0;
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

  -- MariaDB system-versioned tables (PARTITION BY SYSTEM_TIME) are refused, INTERVAL and AUTO layouts included (in 11.8
  -- those exist only for SYSTEM_TIME).
  IF v_method = 'SYSTEM_TIME' THEN
    CALL _fail('tables partitioned by SYSTEM_TIME (system versioning) are not supported');
  END IF;

  IF v_method IS NULL THEN
    -- Unpartitioned: must be empty, so PARTITION BY copies nothing, unless allow_copy accepts one blocking copy.
    SET @partman_rows = NULL;
    SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_rows FROM (SELECT 1 FROM ', v_fq, ' LIMIT 1) AS t');
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
    IF @partman_rows > 0 THEN
      IF NOT v_allow_copy AND NOT v_dry THEN
        CALL _fail('table is not empty; option allow_copy accepts one blocking table copy');
      END IF;
      -- The partitions must cover the data: from the smallest to the largest value of the control column.
      SET v_copy = TRUE, v_qcol = _qi(v_col), v_min_t = NULL, v_max_t = NULL, v_min_i = NULL, v_max_i = NULL;
      SET @partman_min = NULL, @partman_max = NULL;
      SET @partman_q = CONCAT('SELECT ', IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), CONCAT('HEX(MIN(', v_qcol, ')), HEX(MAX(', v_qcol, '))'),
                                            CONCAT('MIN(', v_qcol, '), MAX(', v_qcol, ')')),
                              ' INTO @partman_min, @partman_max FROM ', v_fq);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      IF v_pm = 'range_columns_uuid1' AND (LEFT(@partman_min, 1) <> '1' OR LEFT(@partman_max, 1) <> '1') THEN
        CALL _fail('rows do not look like UUID_TO_BIN(UUID(), 1): the time-swapped v1 layout is required');
      END IF;
      IF v_pm = 'range_columns_uuid7_text' AND SUBSTRING(@partman_min, 15, 1) <> '7' THEN
        CALL _fail('rows do not look like UUIDv7 text: the version digit 7 is expected at position 15');
      END IF;
      IF v_type = 'time' THEN
        -- through the procedure: a custom decoder is a user function, which only dynamic SQL can call
        CALL _decode_value_by(v_pm, v_epoch, v_dec, CAST(@partman_min AS CHAR), v_min_t);
        CALL _decode_value_by(v_pm, v_epoch, v_dec, CAST(@partman_max AS CHAR), v_max_t);
        -- a routine installed without strict mode gets NULL, not an error, for text that is not a time
        IF v_start_t IS NULL AND @partman_min IS NOT NULL AND v_min_t IS NULL THEN
          CALL _fail('the smallest value of the control column is not a valid time; fix it or pass start_partition');
        END IF;
        IF @partman_max IS NOT NULL AND v_max_t IS NULL THEN
          CALL _fail('the largest value of the control column is not a valid time; fix it');
        END IF;
      ELSE
        SET v_min_i = CAST(@partman_min AS SIGNED), v_max_i = CAST(@partman_max AS SIGNED);
      END IF;
    END IF;

    -- Every PRIMARY and UNIQUE key must hold the control column, or the ALTER fails (error 1503): checked here so
    -- that dry_run does not approve it. The text is the server's.
    SET v_badkey = (SELECT INDEX_NAME FROM information_schema.STATISTICS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND NON_UNIQUE = 0
                     GROUP BY INDEX_NAME
                    HAVING SUM(COALESCE(COLUMN_NAME = v_col, 0)) = 0
                     ORDER BY INDEX_NAME <> 'PRIMARY'
                     LIMIT 1);
    IF v_badkey = 'PRIMARY' THEN
      CALL _fail('A PRIMARY KEY must include all columns in the table''s partitioning function');
    ELSEIF v_badkey IS NOT NULL THEN
      CALL _fail('A UNIQUE INDEX must include all columns in the table''s partitioning function');
    END IF;
    -- The same rule covers the subpartitioning columns: each KEY column, or a HASH expression that is one column.
    -- The columns of a longer HASH expression are not read here: the ALTER checks them.
    IF v_sn IS NOT NULL THEN
      SET v_badkey = (SELECT s.INDEX_NAME
                        FROM information_schema.STATISTICS AS s
                        JOIN information_schema.COLUMNS AS c
                          ON c.TABLE_SCHEMA = v_schema AND c.TABLE_NAME = v_table
                         AND IF(v_sm = 'key', LOCATE(_qi(c.COLUMN_NAME), v_sx) > 0,
                                c.COLUMN_NAME = TRIM(BOTH '`' FROM v_sx))
                       WHERE s.TABLE_SCHEMA = v_schema AND s.TABLE_NAME = v_table AND s.NON_UNIQUE = 0
                       GROUP BY s.INDEX_NAME, c.COLUMN_NAME
                      HAVING SUM(COALESCE(s.COLUMN_NAME = c.COLUMN_NAME, 0)) = 0
                       ORDER BY s.INDEX_NAME <> 'PRIMARY'
                       LIMIT 1);
      IF v_badkey = 'PRIMARY' THEN
        CALL _fail('A PRIMARY KEY must include all columns in the table''s partitioning function');
      ELSEIF v_badkey IS NOT NULL THEN
        CALL _fail('A UNIQUE INDEX must include all columns in the table''s partitioning function');
      END IF;
    END IF;

    -- First boundary, then everything up to the target maintenance would use: premake periods past the
    -- one holding NOW() (time) or id 0 (id), or past the first partition when that is later.
    SET v_k = 0, v_list = '';
    IF v_type = 'time' THEN
      -- "now" is UTC for epoch tables, the session time zone for the others
      -- a DATE or DATETIME table with option time_zone: "now" in that zone, whatever the session of this call
      SET v_now = _time_now(v_pm);
      IF v_tz IS NOT NULL AND v_tz <> @@SESSION.time_zone THEN
        SET v_now = CONVERT_TZ(v_now, @@SESSION.time_zone, v_tz);
      END IF;
      SET v_t_first = IF(v_trunc IS NOT NULL, _time_trunc(COALESCE(v_start_t, v_min_t, v_now), v_trunc),
                                              _time_floor(COALESCE(v_start_t, v_min_t, v_now), v_n, v_unit)),
          v_t_ref = GREATEST(v_t_first, _time_floor(v_now, v_n, v_unit), COALESCE(_time_floor(v_max_t, v_n, v_unit), v_t_first)),
          v_t_target = _time_add(v_t_ref, (v_premake + 1) * v_n, v_unit);
      -- a bound past DATETIME is NULL: refuse, never write VALUES LESS THAN (NULL) or stop the loop silently
      IF v_t_target IS NULL THEN
        CALL _fail('partition boundary is past the supported DATETIME range');
      END IF;
      SET v_t_lo = v_t_first;
      WHILE v_t_lo < v_t_target DO
        IF (v_k + 1 + v_haspmax) * COALESCE(v_sn, 1) > 8192 THEN
          CALL _fail(IF(v_sn IS NULL, 'more than 8191 partitions would be created; use a later start_partition or a longer interval',
                        'more than 8192 partitions and subpartitions would be created; use fewer, or a longer interval'));
        END IF;
        SET v_t_hi = _time_add(v_t_first, (v_k + 1) * v_n, v_unit);
        IF v_t_hi IS NULL THEN
          CALL _fail('partition boundary is past the supported DATETIME range');
        END IF;
        -- A step whose two ends give the same bound is zero-width (the hour skipped when clocks go forward
        -- in a TIMESTAMP zone): no partition is made for it
        -- (CALL, not the function: a custom encoder is a user function, which only dynamic SQL can call)
        CALL _encode_time_by(v_pm, v_epoch, v_ctype, v_enc, v_t_lo, v_b_lo);
        CALL _encode_time_by(v_pm, v_epoch, v_ctype, v_enc, v_t_hi, v_b_hi);
        -- a NULL bound is an instant a TIMESTAMP cannot hold: a NULL lower bound still leaves a partition to make
        IF v_b_hi IS NOT NULL AND (v_b_lo IS NULL OR v_b_lo <> v_b_hi) THEN
          SET v_list = CONCAT(v_list, 'PARTITION ', _qi(_time_name(v_t_lo, v_unit, v_dts)),
                              ' VALUES LESS THAN (', v_b_hi, ')',
                              _part_place(_time_name(v_t_lo, v_unit, v_dts), v_sn, v_dd), ', ');
        END IF;
        SET v_k = v_k + 1, v_t_lo = v_t_hi;
      END WHILE;
    ELSE
      SET v_i_first = IF(v_has_start, v_offset + FLOOR((v_start_i - v_offset) / v_n) * v_n,
                         IF(v_min_i IS NOT NULL, v_offset + FLOOR((v_min_i - v_offset) / v_n) * v_n, v_offset)),
          v_i_cur = v_offset + FLOOR((COALESCE(v_max_i, 0) - v_offset) / v_n) * v_n,
          v_i_ref = GREATEST(v_i_first, v_i_cur),
          v_i_target = v_i_ref + (v_premake + 1) * v_n;
      WHILE v_i_first + v_k * v_n < v_i_target DO
        IF (v_k + 1 + v_haspmax) * COALESCE(v_sn, 1) > 8192 THEN
          CALL _fail(IF(v_sn IS NULL, 'more than 8191 partitions would be created; use a later start_partition or a longer interval',
                        'more than 8192 partitions and subpartitions would be created; use fewer, or a longer interval'));
        END IF;
        SET v_list = CONCAT(v_list, 'PARTITION ', _qi(CONCAT('p', v_i_first + v_k * v_n)),
                            IF(v_pm = 'list_columns', CONCAT(' VALUES IN (', v_i_first + v_k * v_n, ')'),
                               CONCAT(' VALUES LESS THAN (', v_i_first + (v_k + 1) * v_n, ')')),
                            _part_place(CONCAT('p', v_i_first + v_k * v_n), v_sn, v_dd), ', ');
        SET v_k = v_k + 1;
      END WHILE;
    END IF;

    INSERT INTO part_config (table_schema, table_name, control_column, control_type, partition_type,
                             partition_method, epoch, has_pmax, time_zone,
                             partition_interval, offset_id, date_trunc_interval, premake, infinite_time_partitions,
                             retention, retention_keep_table, retention_keep_index, retention_schema,
                             automatic_maintenance, maintenance_order,
                             sub_partition_method, sub_partition_expr, sub_partitions,
                             partition_data_directory, datetime_string, time_encoder, time_decoder)
    VALUES (v_schema, v_table, v_col, v_ctype, v_type, v_pm, v_epoch, v_haspmax, v_tz,
            v_norm, v_offset, LOWER(v_trunc), v_premake, v_infinite,
            v_retention, v_keep_table, v_keep_index, v_rschema, v_auto, v_order,
            v_sm, v_sx, v_sn, v_dd, v_dts, v_enc, v_dec);
    SET v_id = LAST_INSERT_ID();
    SET SESSION lock_wait_timeout = (SELECT LEAST(GREATEST(lock_wait_timeout, 1), 3600) FROM part_config WHERE id = v_id);
    -- UNIX_TIMESTAMP of a TIMESTAMP(n) column is a DECIMAL, which partitioning refuses: FLOOR makes it an integer
    SET v_by = CASE v_pm
                 WHEN 'range_unix_timestamp' THEN
                   CONCAT('RANGE (', IF(v_coltype LIKE 'timestamp(%', 'FLOOR(UNIX_TIMESTAMP(', 'UNIX_TIMESTAMP('), _qi(v_col),
                          IF(v_coltype LIKE 'timestamp(%', '))', ')'), ')')
                 WHEN 'list_columns' THEN CONCAT('LIST COLUMNS(', _qi(v_col), ')')
                 ELSE CONCAT('RANGE COLUMNS(', _qi(v_col), ')') END;
    SET v_clause = CONCAT('PARTITION BY ', v_by,
                       IF(v_sn IS NULL, '', CONCAT(' SUBPARTITION BY ', UPPER(v_sm), '(', COALESCE(v_sx, ''), ') SUBPARTITIONS ', v_sn)), ' (',
                       IF(v_haspmax, CONCAT(v_list, 'PARTITION pmax VALUES LESS THAN (MAXVALUE)', _part_place('pmax', v_sn, v_dd)),
                          LEFT(v_list, CHAR_LENGTH(v_list) - 2)), ')');
    SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' ', v_clause);
    IF v_dry THEN
      -- logged while the config row still exists (_log reads the table name from it), then the row goes
      CALL _log(v_id, 'create_parent', 'dry_run', v_sql, NULL);
      DELETE FROM part_config WHERE id = v_id;
      SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
      SELECT v_sql AS alter_sql, v_clause AS partition_clause,
             _gh_ost_cmd(v_schema, v_table, v_clause) AS gh_ost,
             _pt_osc_cmd(v_schema, v_table, v_clause) AS pt_osc,
             IF(_server_flavor() = 'mysql', _spirit_cmd(v_schema, v_table, v_clause), NULL) AS spirit,
             IF(LOCATE(',', v_schema) > 0 OR LOCATE(',', v_table) > 0,
                'pt_osc is NULL: a comma in the schema or table name cannot be written in the DSN; write it by hand',
                CAST(NULL AS CHAR)) AS note;
      LEAVE main;
    END IF;
    CALL _exec(v_id, 'create_parent', v_sql, FALSE, v_ok, v_msg);
    SET SESSION lock_wait_timeout = v_old_lwt;
    IF NOT v_ok THEN
      DELETE FROM part_config WHERE id = v_id;
      CALL _fail(v_msg);
    END IF;
    IF v_pm IN ('range_columns_uuid7', 'range_columns_uuid1') THEN
      -- The bounds must come back from information_schema as the instants that were written: how a BINARY
      -- literal is rendered there depends on the server (_bin_bound_hex reads both forms). The table is empty,
      -- so undo is safe.
      SET v_badn = (SELECT COUNT(*) FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
                       AND PARTITION_DESCRIPTION <> 'MAXVALUE'
                       AND _bin_bound_hex(PARTITION_DESCRIPTION) IS NULL);
      IF v_badn = 0 THEN
        -- the first bound must be the instant that was written
        CALL _encode_time(v_id, _time_add(v_t_first, v_n, v_unit), v_txt);
        SET v_badn = (SELECT COUNT(*) FROM information_schema.PARTITIONS
                       WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_ORDINAL_POSITION = 1
                         AND NOT (BINARY _bin_bound_hex(PARTITION_DESCRIPTION) <=> BINARY UPPER(SUBSTRING(v_txt, 3, 32))));
      END IF;
      IF v_badn > 0 THEN
        CALL _exec(v_id, 'create_parent', CONCAT('ALTER TABLE ', v_fq, ' REMOVE PARTITIONING'), FALSE, v_ok, v_msg);
        DELETE FROM part_config WHERE id = v_id;
        CALL _fail('uuid7 control columns are not supported on this server version');
      END IF;
    END IF;
  ELSE
    -- Already partitioned: adopt it if the layout is the one maintenance expects.
    IF v_has_start THEN
      CALL _fail('option start_partition cannot be used on a table that is already partitioned');
    END IF;
    IF v_sn IS NOT NULL THEN
      CALL _fail('sub_partition options are for a new layout; an adopted table keeps the subpartitioning it has');
    END IF;
    -- Subpartitions of an adopted table are read, not chosen: HASH or KEY (not LINEAR), the same count everywhere.
    SELECT MAX(SUBPARTITION_METHOD), MAX(SUBPARTITION_EXPRESSION) INTO v_apm, v_sx
      FROM information_schema.PARTITIONS
     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL;
    IF v_apm IS NOT NULL THEN
      IF v_apm NOT IN ('HASH', 'KEY') THEN
        CALL _fail(CONCAT('subpartitioning ', LEFT(v_apm, 20), ' is not supported; HASH and KEY are'));
      END IF;
      SET v_sm = LOWER(v_apm);
      -- KEY() may have no expression text: keep NULL, never an empty string
      SET v_sx = NULLIF(TRIM(v_sx), '');
      SET v_sn = (SELECT COUNT(*) FROM information_schema.PARTITIONS
                   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_ORDINAL_POSITION = 1);
      IF v_kt_set AND v_keep_table = 1 THEN
        CALL _fail('retention_keep_table needs EXCHANGE, which MySQL refuses on subpartitions; use false');
      END IF;
      SET v_keep_table = 0;
    ELSE
      SET v_sx = NULL;
    END IF;
    SET v_apm = NULL;
    -- The expression, in a normal form: lower case, no backticks, no double quotes, no blanks. A table created with
    -- ANSI_QUOTES in sql_mode keeps its identifiers in double quotes in PARTITION_EXPRESSION, whatever the session now.
    SET v_ne = LOWER(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(v_expr, '`', ''), '"', ''), ' ', ''), CHAR(9), ''), CHAR(10), '')),
        v_nc = LOWER(REPLACE(REPLACE(REPLACE(v_col, '`', ''), '"', ''), ' ', ''));
    SET v_apm = NULL;
    IF v_method = 'RANGE COLUMNS' AND v_ne = v_nc AND v_pm <> 'list_columns' AND v_pm <> 'range_unix_timestamp' THEN
      -- range_columns (DATE, DATETIME, integer id), range_int_epoch (option epoch), range_columns_uuid7 (option uuid)
      SET v_apm = v_pm;
    ELSEIF v_method = 'RANGE' THEN
      SET v_apm = CASE v_ne
                    WHEN CONCAT('to_days(', v_nc, ')') THEN 'range_to_days'
                    WHEN CONCAT('to_seconds(', v_nc, ')') THEN 'range_to_seconds'
                    WHEN CONCAT('year(', v_nc, ')') THEN 'range_year'
                    WHEN CONCAT('unix_timestamp(', v_nc, ')') THEN 'range_unix_timestamp'
                    WHEN CONCAT('floor(unix_timestamp(', v_nc, '))') THEN 'range_unix_timestamp'
                  END;
    ELSEIF v_method = 'LIST COLUMNS' AND v_ne = v_nc AND v_pm = 'list_columns' THEN
      SET v_apm = 'list_columns';
    END IF;
    IF v_apm IS NULL THEN
      IF v_pm = 'list_columns' THEN
        CALL _fail(CONCAT('option list needs a table partitioned by LIST COLUMNS(', v_col, '), found ', v_method));
      ELSEIF v_method = 'LIST COLUMNS' AND v_ne = v_nc THEN
        CALL _fail(CONCAT('a LIST COLUMNS(', v_col, ') table: use option list (id column, one id per partition) to adopt it'));
      END IF;
      -- found <method> comes first so a cut never drops it; worst case: 9 + 78 literal + 13 (method) + 20 (column) = 120 characters
      CALL _fail(CONCAT('found ', v_method, '; need RANGE COLUMNS(', LEFT(v_col, 20),
                        ') or RANGE (TO_DAYS|TO_SECONDS|YEAR|UNIX_TIMESTAMP)'));
    END IF;
    IF v_apm IN ('range_to_days', 'range_to_seconds', 'range_year') AND (v_pm <> 'range_columns' OR v_type <> 'time') THEN
      CALL _fail('a TO_DAYS, TO_SECONDS or YEAR layout needs a DATE or DATETIME column, without option epoch or uuid');
    END IF;
    IF v_apm = 'range_unix_timestamp' AND v_pm <> 'range_unix_timestamp' THEN
      CALL _fail(CONCAT('a UNIX_TIMESTAMP layout needs a TIMESTAMP column, ', p_column, ' is ', v_coltype));
    END IF;
    IF v_pm = 'range_unix_timestamp' AND v_apm <> 'range_unix_timestamp' THEN
      CALL _fail(CONCAT('a TIMESTAMP column needs RANGE (UNIX_TIMESTAMP(', v_col, ')), found ', v_method));
    END IF;
    -- what the bounds of the layout can express
    IF v_apm = 'range_to_days' AND v_unit IN ('SECOND', 'MINUTE', 'HOUR') THEN
      CALL _fail(CONCAT('interval ', v_norm, ' does not fit a TO_DAYS layout: its bounds are whole days; use a day or longer interval'));
    END IF;
    IF v_apm = 'range_year' AND v_unit <> 'YEAR' THEN
      CALL _fail(CONCAT('interval ', v_norm, ' does not fit a YEAR layout: its bounds are whole years; use an interval of years, e.g. ''1 year'''));
    END IF;
    SET v_pm = v_apm;
    IF v_pm = 'list_columns' THEN
      SET v_haspmax = 0;
    END IF;
    IF v_pm = 'range_columns_custom' AND v_sn IS NOT NULL THEN
      CALL _fail('a table with subpartitions cannot be adopted with options time_encoder and time_decoder');
    END IF;

    SET v_nparts = (SELECT COUNT(*) FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
                       AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1));
    SELECT PARTITION_NAME, PARTITION_DESCRIPTION INTO v_last_name, v_last_desc
      FROM information_schema.PARTITIONS
     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
       AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1)
     ORDER BY PARTITION_ORDINAL_POSITION DESC LIMIT 1;
    IF v_pm = 'list_columns' THEN
      -- one integer per partition
      SET v_badn = (SELECT COUNT(*) FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
                       AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1)
                       AND PARTITION_DESCRIPTION NOT REGEXP '^-?[0-9]{1,18}$');
      IF v_nparts < 1 OR v_badn > 0 THEN
        CALL _fail('a LIST COLUMNS layout is adopted only when every partition holds exactly one integer value, VALUES IN (id)');
      END IF;
    ELSEIF v_haspmax THEN
      IF v_nparts < 2 OR v_last_name <> 'pmax' OR v_last_desc <> 'MAXVALUE' THEN
        CALL _fail('last partition must be pmax (MAXVALUE), after another one; with no pmax partition use option pmax false');
      END IF;
    ELSEIF v_nparts < 1 OR v_last_desc = 'MAXVALUE' THEN
      CALL _fail('option pmax false: the table has a MAXVALUE partition; drop it first or leave pmax at its default');
    END IF;
    IF v_pm IN ('range_columns_uuid7', 'range_columns_uuid1') THEN
      SET v_badn = (SELECT COUNT(*) FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
                       AND PARTITION_DESCRIPTION <> 'MAXVALUE'
                       AND _bin_bound_hex(PARTITION_DESCRIPTION) IS NULL);
      IF v_badn > 0 THEN
        CALL _fail('uuid7 control columns are not supported on this server version');
      END IF;
    END IF;
    IF v_pm = 'range_columns_uuid7_text' THEN
      SET v_badn = (SELECT COUNT(*) FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
                       AND PARTITION_DESCRIPTION <> 'MAXVALUE'
                       AND PARTITION_DESCRIPTION NOT REGEXP '^''[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f-]{22}''$');
      IF v_badn > 0 THEN
        CALL _fail('existing bounds do not look like UUID text (xxxxxxxx-xxxx-0000-0000-000000000000)');
      END IF;
    END IF;
    -- rows already in the table must have the layout the bounds assume
    IF v_pm IN ('range_columns_uuid1', 'range_columns_uuid7_text') THEN
      SET @partman_min = NULL, @partman_max = NULL;
      SET v_qcol = _qi(v_col);
      SET @partman_q = CONCAT('SELECT ', IF(v_pm = 'range_columns_uuid1', CONCAT('HEX(MIN(', v_qcol, ')), HEX(MAX(', v_qcol, '))'),
                                            CONCAT('MIN(', v_qcol, '), MAX(', v_qcol, ')')),
                              ' INTO @partman_min, @partman_max FROM ', v_fq);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      IF v_pm = 'range_columns_uuid1' AND @partman_min IS NOT NULL
         AND (LEFT(@partman_min, 1) <> '1' OR LEFT(@partman_max, 1) <> '1') THEN
        CALL _fail('rows do not look like UUID_TO_BIN(UUID(), 1): the time-swapped v1 layout is required');
      END IF;
      IF v_pm = 'range_columns_uuid7_text' AND @partman_min IS NOT NULL AND SUBSTRING(@partman_min, 15, 1) <> '7' THEN
        CALL _fail('rows do not look like UUIDv7 text: the version digit 7 is expected at position 15');
      END IF;
    END IF;
    IF v_pm = 'range_columns_text' THEN
      -- every existing bound must be a string of exactly that format (fixed width, zero padded): it parses and
      -- formats back to itself. MAXVALUE is the catch-all.
      SELECT COUNT(*), MIN(PARTITION_DESCRIPTION) INTO v_badn, v_txt
        FROM information_schema.PARTITIONS
       WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
         AND PARTITION_DESCRIPTION <> 'MAXVALUE'
         AND COALESCE(DATE_FORMAT(STR_TO_DATE(TRIM(BOTH '''' FROM PARTITION_DESCRIPTION), _text_format(v_epoch)), _text_format(v_epoch))
                      <> TRIM(BOTH '''' FROM PARTITION_DESCRIPTION), TRUE);
      IF v_badn > 0 THEN
        CALL _fail(CONCAT('existing bound ', LEFT(v_txt, 30), ' does not match text_format ', v_tf));
      END IF;
    END IF;

    INSERT INTO part_config (table_schema, table_name, control_column, control_type, partition_type,
                             partition_method, epoch, has_pmax, time_zone,
                             partition_interval, offset_id, date_trunc_interval, premake, infinite_time_partitions,
                             retention, retention_keep_table, retention_keep_index, retention_schema,
                             automatic_maintenance, maintenance_order,
                             sub_partition_method, sub_partition_expr, sub_partitions,
                             partition_data_directory, datetime_string, time_encoder, time_decoder)
    VALUES (v_schema, v_table, v_col, v_ctype, v_type, v_pm, v_epoch, v_haspmax, v_tz,
            v_norm, v_offset, LOWER(v_trunc), v_premake, v_infinite,
            v_retention, v_keep_table, v_keep_index, v_rschema, v_auto, v_order,
            v_sm, v_sx, v_sn, v_dd, v_dts, v_enc, v_dec);
    SET v_id = LAST_INSERT_ID();
    IF v_pm = 'range_columns_custom' THEN
      -- every existing bound must be one the encoder gives (so the dump of the table can re-create it). The check
      -- needs the configuration row, so a failure takes the row out again before it goes on.
      BEGIN
        DECLARE EXIT HANDLER FOR SQLEXCEPTION
        BEGIN
          DELETE FROM part_config WHERE id = v_id;
          SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
          RESIGNAL;
        END;
        CALL _check_custom_bounds(v_id);
      END;
    END IF;
    IF v_dry THEN
      CALL _log(v_id, 'create_parent', 'dry_run', NULL, 'table would be adopted; no ALTER needed');
      DELETE FROM part_config WHERE id = v_id;
      SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
      SELECT CAST(NULL AS CHAR) AS alter_sql, CAST(NULL AS CHAR) AS partition_clause, CAST(NULL AS CHAR) AS gh_ost,
             CAST(NULL AS CHAR) AS pt_osc, CAST(NULL AS CHAR) AS spirit, 'table would be adopted; no ALTER needed' AS note;
      LEAVE main;
    END IF;
    CALL _log(v_id, 'create_parent', 'ok', NULL, 'adopted existing partition layout');
    CALL _maintain_one(v_id, NULL, FALSE);
    SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
  END IF;
END$$

DELIMITER ;
