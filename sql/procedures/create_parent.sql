DROP PROCEDURE IF EXISTS create_parent;

DELIMITER $$

-- Put a table under management.
--   p_table    'schema.table', empty and unpartitioned, or already partitioned
--              by RANGE COLUMNS(p_column) with pmax VALUES LESS THAN (MAXVALUE) last
--   p_type     'time' (DATE/DATETIME column) or 'id' (integer column)
--   p_interval '<n> minute|hour|day|week|month|year' (or hourly, daily, weekly, monthly, quarterly,
--              yearly), or an integer for id. Minute and hour intervals need a DATETIME column
--              and must divide 1440 minutes evenly. Stored as '<n> <unit>'.
--   p_premake  partitions to keep ahead of the current one (NULL = setting default_premake, 4)
CREATE PROCEDURE create_parent(IN p_table VARCHAR(130), IN p_column VARCHAR(64), IN p_type VARCHAR(8),
                               IN p_interval VARCHAR(32), IN p_premake INT)
BEGIN
  DECLARE v_schema, v_table, v_col, v_method, v_last_name VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_unit VARCHAR(8);
  DECLARE v_norm VARCHAR(32);
  DECLARE v_expr, v_last_desc, v_fq, v_list, v_sql, v_msg TEXT;
  DECLARE v_premake INT DEFAULT COALESCE(p_premake, CAST(_setting('default_premake') AS UNSIGNED), 4);
  DECLARE v_n, v_k, v_nparts BIGINT;
  DECLARE v_id INT UNSIGNED;
  DECLARE v_ok BOOL;
  DECLARE v_start DATETIME;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;

  IF p_table IS NULL OR LOCATE('.', p_table) = 0 THEN
    CALL _fail('table must be schema-qualified, e.g. app.events');
  END IF;
  SET v_schema = REPLACE(SUBSTRING_INDEX(p_table, '.', 1), '`', ''),
      v_table = REPLACE(SUBSTRING(p_table, LOCATE('.', p_table) + 1), '`', '');
  IF p_type IS NULL OR p_type NOT IN ('time', 'id') THEN
    CALL _fail('type must be ''time'' or ''id''');
  END IF;
  IF v_premake < 0 THEN
    CALL _fail('premake must be >= 0');
  END IF;
  CALL _parse_interval(p_type, p_interval, v_n, v_unit);

  IF NOT EXISTS (SELECT 1 FROM information_schema.TABLES
                  WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND TABLE_TYPE = 'BASE TABLE') THEN
    CALL _fail(CONCAT('table not found: ', p_table));
  END IF;
  IF EXISTS (SELECT 1 FROM part_config WHERE table_schema = v_schema AND table_name = v_table) THEN
    CALL _fail(CONCAT('already managed: ', p_table));
  END IF;
  SELECT MAX(COLUMN_NAME), MAX(DATA_TYPE) INTO v_col, v_ctype
    FROM information_schema.COLUMNS
   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND COLUMN_NAME = p_column;
  IF v_col IS NULL THEN
    CALL _fail(CONCAT('column not found: ', p_column));
  END IF;
  IF p_type = 'time' AND v_ctype NOT IN ('date', 'datetime') THEN
    CALL _fail('time partitioning needs a DATE or DATETIME column (RANGE COLUMNS does not accept TIMESTAMP)');
  END IF;
  IF p_type = 'id' AND v_ctype NOT IN ('tinyint', 'smallint', 'mediumint', 'int', 'bigint') THEN
    CALL _fail('id partitioning needs an integer column');
  END IF;
  SET v_norm = IF(p_type = 'time', CONCAT(v_n, ' ', LOWER(v_unit)), p_interval);
  IF p_type = 'time' AND v_unit IN ('MINUTE', 'HOUR') THEN
    IF v_ctype = 'date' THEN
      CALL _fail(CONCAT('a DATE column cannot be partitioned by ', LOWER(v_unit), 's; use a DATETIME column'));
    END IF;
    IF 1440 MOD (v_n * IF(v_unit = 'HOUR', 60, 1)) <> 0 THEN
      CALL _fail(CONCAT('interval ', v_norm, ' must divide 1440 minutes (one day) evenly'));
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

    SET v_k = 0, v_list = '';
    IF p_type = 'time' THEN
      SET v_start = _time_floor(NOW(), v_n, v_unit);
      WHILE v_k <= v_premake DO
        SET v_list = CONCAT(v_list, 'PARTITION ', _qi(_time_name(_time_add(v_start, v_k * v_n, v_unit), v_unit)),
                            ' VALUES LESS THAN (', _time_literal(_time_add(v_start, (v_k + 1) * v_n, v_unit), v_ctype), '), ');
        SET v_k = v_k + 1;
      END WHILE;
    ELSE
      WHILE v_k <= v_premake DO
        SET v_list = CONCAT(v_list, 'PARTITION ', _qi(CONCAT('p', v_k * v_n)),
                            ' VALUES LESS THAN (', (v_k + 1) * v_n, '), ');
        SET v_k = v_k + 1;
      END WHILE;
    END IF;

    INSERT INTO part_config (table_schema, table_name, control_column, control_type, partition_type,
                             partition_interval, premake)
    VALUES (v_schema, v_table, v_col, v_ctype, p_type, v_norm, v_premake);
    SET v_id = LAST_INSERT_ID();
    SET SESSION lock_wait_timeout = (SELECT lock_wait_timeout FROM part_config WHERE id = v_id);
    SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' PARTITION BY RANGE COLUMNS(', _qi(v_col), ') (', v_list,
                       'PARTITION pmax VALUES LESS THAN (MAXVALUE))');
    CALL _exec(v_id, 'create_parent', v_sql, FALSE, v_ok, v_msg);
    SET SESSION lock_wait_timeout = v_old_lwt;
    IF NOT v_ok THEN
      DELETE FROM part_config WHERE id = v_id;
      CALL _fail(v_msg);
    END IF;
  ELSE
    -- Already partitioned: adopt it if the layout is the one maintenance expects.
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
                             partition_interval, premake)
    VALUES (v_schema, v_table, v_col, v_ctype, p_type, v_norm, v_premake);
    SET v_id = LAST_INSERT_ID();
    CALL _log(v_id, 'create_parent', 'ok', NULL, 'adopted existing partition layout');
    CALL _maintain_one(v_id, FALSE);
    SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
  END IF;
END$$

DELIMITER ;
