-- mysql_partman: partition management for MySQL 8.0+.
-- Install:  mysql -u root -p < sql/partman.sql
-- Safe to run again: tables are kept, routines and the event are replaced.

CREATE DATABASE IF NOT EXISTS partman;
USE partman;

CREATE TABLE IF NOT EXISTS part_config (
  id                     INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  table_schema           VARCHAR(64)  NOT NULL,
  table_name             VARCHAR(64)  NOT NULL,
  control_column         VARCHAR(64)  NOT NULL,
  control_type           VARCHAR(16)  NOT NULL COMMENT 'DATA_TYPE of control_column',
  partition_type         ENUM('time','id') NOT NULL,
  partition_interval     VARCHAR(32)  NOT NULL COMMENT '''1 day'', ''1 week'', ''1 month'', ''1 year'' or an integer for id',
  premake                INT UNSIGNED NOT NULL DEFAULT 4 COMMENT 'partitions kept ahead of the current one',
  retention              VARCHAR(32)  NULL COMMENT 'same format as partition_interval; NULL keeps everything',
  retention_keep_table   TINYINT(1)   NOT NULL DEFAULT 0 COMMENT '1 = EXCHANGE expired partitions into archive tables instead of dropping the data',
  retention_schema       VARCHAR(64)  NULL COMMENT 'schema for archive tables; NULL = same schema as the parent',
  max_partitions_per_run INT UNSIGNED NOT NULL DEFAULT 100 COMMENT 'refuse to create more partitions than this in one run',
  lock_wait_timeout      INT UNSIGNED NOT NULL DEFAULT 5 COMMENT 'seconds, applied to every statement maintenance runs',
  lock_retries           INT UNSIGNED NOT NULL DEFAULT 3 COMMENT 'extra attempts after a lock wait timeout',
  lock_retry_sleep       INT UNSIGNED NOT NULL DEFAULT 2 COMMENT 'seconds between attempts',
  automatic_maintenance  TINYINT(1)   NOT NULL DEFAULT 1 COMMENT '0 = skipped by run_maintenance()',
  last_run_at            DATETIME     NULL,
  created_at             DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  UNIQUE KEY uk_table (table_schema, table_name)
) ENGINE = InnoDB;

CREATE TABLE IF NOT EXISTS part_log (
  id           BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  logged_at    DATETIME(3)  NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  config_id    INT UNSIGNED NULL,
  table_schema VARCHAR(64)  NULL,
  table_name   VARCHAR(64)  NULL,
  action       VARCHAR(32)  NOT NULL COMMENT 'create_parent, premake, retention, check_pmax, maintenance',
  status       VARCHAR(16)  NOT NULL COMMENT 'ok, dry_run, retry, error, alert, skip',
  statement    TEXT         NULL,
  message      TEXT         NULL,
  KEY ix_logged_at (logged_at),
  KEY ix_table (table_schema, table_name, logged_at)
) ENGINE = InnoDB;

DROP FUNCTION IF EXISTS _qi;
DROP FUNCTION IF EXISTS _time_add;
DROP FUNCTION IF EXISTS _time_floor;
DROP FUNCTION IF EXISTS _time_name;
DROP FUNCTION IF EXISTS _time_literal;
DROP PROCEDURE IF EXISTS _fail;
DROP PROCEDURE IF EXISTS _log;
DROP PROCEDURE IF EXISTS _parse_interval;
DROP PROCEDURE IF EXISTS _exec;
DROP PROCEDURE IF EXISTS _maintain_one;
DROP PROCEDURE IF EXISTS create_parent;
DROP PROCEDURE IF EXISTS run_maintenance_table;
DROP PROCEDURE IF EXISTS run_maintenance;

DELIMITER $$

-- Quote an identifier.
CREATE FUNCTION _qi(p_name VARCHAR(64)) RETURNS VARCHAR(130)
  DETERMINISTIC NO SQL
RETURN CONCAT('`', REPLACE(p_name, '`', '``'), '`')$$

CREATE FUNCTION _time_add(p_ts DATETIME, p_n BIGINT, p_unit VARCHAR(8)) RETURNS DATETIME
  DETERMINISTIC NO SQL
RETURN CASE p_unit
  WHEN 'DAY'   THEN p_ts + INTERVAL p_n DAY
  WHEN 'WEEK'  THEN p_ts + INTERVAL p_n WEEK
  WHEN 'MONTH' THEN p_ts + INTERVAL p_n MONTH
  WHEN 'YEAR'  THEN p_ts + INTERVAL p_n YEAR
END$$

-- Start of the period that contains p_ts. Weeks start on Monday.
CREATE FUNCTION _time_floor(p_ts DATETIME, p_unit VARCHAR(8)) RETURNS DATETIME
  DETERMINISTIC NO SQL
RETURN CASE p_unit
  WHEN 'DAY'   THEN CAST(DATE(p_ts) AS DATETIME)
  WHEN 'WEEK'  THEN CAST(DATE(p_ts) - INTERVAL WEEKDAY(p_ts) DAY AS DATETIME)
  WHEN 'MONTH' THEN CAST(DATE_FORMAT(p_ts, '%Y-%m-01') AS DATETIME)
  WHEN 'YEAR'  THEN CAST(DATE_FORMAT(p_ts, '%Y-01-01') AS DATETIME)
END$$

-- Partition name from its lower bound: p20261110, p202611, p2026.
CREATE FUNCTION _time_name(p_lower DATETIME, p_unit VARCHAR(8)) RETURNS VARCHAR(64)
  DETERMINISTIC NO SQL
RETURN CONCAT('p', DATE_FORMAT(p_lower, CASE p_unit
  WHEN 'MONTH' THEN '%Y%m'
  WHEN 'YEAR'  THEN '%Y'
  ELSE '%Y%m%d'
END))$$

CREATE FUNCTION _time_literal(p_ts DATETIME, p_ctype VARCHAR(16)) RETURNS VARCHAR(32)
  DETERMINISTIC NO SQL
RETURN QUOTE(DATE_FORMAT(p_ts, IF(p_ctype = 'date', '%Y-%m-%d', '%Y-%m-%d %H:%i:%s')))$$

CREATE PROCEDURE _fail(IN p_msg TEXT)
BEGIN
  DECLARE v_msg VARCHAR(128) DEFAULT LEFT(CONCAT('partman: ', p_msg), 128);
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
END$$

CREATE PROCEDURE _log(IN p_id INT UNSIGNED, IN p_action VARCHAR(32), IN p_status VARCHAR(16),
                      IN p_stmt TEXT, IN p_msg TEXT)
BEGIN
  INSERT INTO part_log (config_id, table_schema, table_name, action, status, statement, message)
  SELECT p_id, c.table_schema, c.table_name, p_action, p_status, p_stmt, p_msg
    FROM (SELECT 1) AS one
    LEFT JOIN part_config AS c ON c.id = p_id;
END$$

-- '1 day' -> (1, 'DAY'); '100000' with type id -> (100000, 'ID').
CREATE PROCEDURE _parse_interval(IN p_type VARCHAR(8), IN p_text VARCHAR(32),
                                 OUT p_n BIGINT, OUT p_unit VARCHAR(8))
BEGIN
  DECLARE v_text VARCHAR(32) DEFAULT LOWER(TRIM(p_text));
  SET p_n = NULL, p_unit = NULL;
  IF p_type = 'id' THEN
    IF v_text REGEXP '^[0-9]+$' THEN
      SET p_n = CAST(v_text AS UNSIGNED), p_unit = 'ID';
    END IF;
  ELSE
    SET v_text = CASE v_text
      WHEN 'daily'   THEN '1 day'
      WHEN 'weekly'  THEN '1 week'
      WHEN 'monthly' THEN '1 month'
      WHEN 'yearly'  THEN '1 year'
      ELSE v_text
    END;
    IF v_text REGEXP '^[0-9]+ +(day|week|month|year)s?$' THEN
      SET p_n = CAST(SUBSTRING_INDEX(v_text, ' ', 1) AS UNSIGNED),
          p_unit = UPPER(TRIM(TRAILING 's' FROM SUBSTRING_INDEX(v_text, ' ', -1)));
    END IF;
  END IF;
  IF p_n IS NULL OR p_n = 0 THEN
    CALL _fail(CONCAT('invalid ', COALESCE(p_type, '?'), ' interval: ', COALESCE(p_text, 'NULL')));
  END IF;
END$$

-- Run one DDL statement, retrying on lock wait timeout and deadlock.
-- The caller sets lock_wait_timeout. Every attempt is logged.
CREATE PROCEDURE _exec(IN p_id INT UNSIGNED, IN p_action VARCHAR(32), IN p_sql TEXT,
                       IN p_dry_run BOOL, OUT p_ok BOOL, OUT p_msg TEXT)
BEGIN
  DECLARE v_try INT UNSIGNED DEFAULT 0;
  DECLARE v_errno INT DEFAULT 0;
  DECLARE v_retries INT UNSIGNED;
  DECLARE v_sleep INT UNSIGNED;

  SET p_ok = FALSE, p_msg = NULL;
  SET v_retries = COALESCE((SELECT lock_retries FROM part_config WHERE id = p_id), 3),
      v_sleep = COALESCE((SELECT lock_retry_sleep FROM part_config WHERE id = p_id), 2);

  IF p_dry_run THEN
    CALL _log(p_id, p_action, 'dry_run', p_sql, NULL);
    SET p_ok = TRUE;
  ELSE
    attempt: LOOP
      SET v_try = v_try + 1, v_errno = 0;
      BEGIN
        DECLARE EXIT HANDLER FOR SQLEXCEPTION
          GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, p_msg = MESSAGE_TEXT;
        SET @partman_ddl = p_sql;
        PREPARE partman_ddl FROM @partman_ddl;
        EXECUTE partman_ddl;
        DEALLOCATE PREPARE partman_ddl;
      END;
      IF v_errno = 0 THEN
        CALL _log(p_id, p_action, 'ok', p_sql, NULL);
        SET p_ok = TRUE;
        LEAVE attempt;
      ELSEIF v_errno IN (1205, 1213) AND v_try <= v_retries THEN
        CALL _log(p_id, p_action, 'retry', p_sql, CONCAT('attempt ', v_try, ', errno ', v_errno, ': ', p_msg));
        DO SLEEP(v_sleep);
      ELSE
        CALL _log(p_id, p_action, 'error', p_sql, CONCAT('attempt ', v_try, ', errno ', v_errno, ': ', p_msg));
        LEAVE attempt;
      END IF;
    END LOOP;
  END IF;
END$$

-- Premake, pmax check and retention for one managed table.
CREATE PROCEDURE _maintain_one(IN p_id INT UNSIGNED, IN p_dry_run BOOL)
proc: BEGIN
  DECLARE v_schema, v_table, v_col, v_rschema, v_last_name, v_part, v_archive VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_ptype, v_unit, v_runit VARCHAR(8);
  DECLARE v_interval, v_retention VARCHAR(32);
  DECLARE v_premake, v_maxrun, v_lwt INT UNSIGNED;
  DECLARE v_keep TINYINT;
  DECLARE v_n, v_rn, v_k, v_nparts, v_pmax_rows BIGINT;
  DECLARE v_fq, v_afq, v_qcol, v_list, v_sql, v_msg, v_last_desc, v_prev_desc, v_drop TEXT;
  DECLARE v_pmax_max VARCHAR(64);
  DECLARE v_too_many, v_ok BOOL DEFAULT FALSE;
  DECLARE v_t_last, v_t_target, v_t_lo, v_t_cut DATETIME;
  DECLARE v_i_last, v_i_target, v_i_lo, v_i_max, v_i_cut BIGINT;

  SELECT table_schema, table_name, control_column, control_type, partition_type, partition_interval,
         premake, retention, retention_keep_table, retention_schema, max_partitions_per_run, lock_wait_timeout
    INTO v_schema, v_table, v_col, v_ctype, v_ptype, v_interval,
         v_premake, v_retention, v_keep, v_rschema, v_maxrun, v_lwt
    FROM part_config WHERE id = p_id;

  SET SESSION lock_wait_timeout = v_lwt;
  SET SESSION group_concat_max_len = 1048576;
  SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table)), v_qcol = _qi(v_col);
  CALL _parse_interval(v_ptype, v_interval, v_n, v_unit);

  -- Layout: ..., <last range partition>, pmax VALUES LESS THAN (MAXVALUE)
  SET v_nparts = (SELECT COUNT(*) FROM information_schema.PARTITIONS
                   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL);
  SET v_last_name = (SELECT PARTITION_NAME FROM information_schema.PARTITIONS
                      WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                      ORDER BY PARTITION_ORDINAL_POSITION DESC LIMIT 1);
  SET v_last_desc = (SELECT PARTITION_DESCRIPTION FROM information_schema.PARTITIONS
                      WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                      ORDER BY PARTITION_ORDINAL_POSITION DESC LIMIT 1);
  SET v_prev_desc = (SELECT PARTITION_DESCRIPTION FROM information_schema.PARTITIONS
                      WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                      ORDER BY PARTITION_ORDINAL_POSITION DESC LIMIT 1 OFFSET 1);
  IF v_nparts < 2 OR v_last_name <> 'pmax' OR v_last_desc <> 'MAXVALUE' THEN
    CALL _log(p_id, 'maintenance', 'error', NULL,
              'unexpected layout: the last partition must be pmax VALUES LESS THAN (MAXVALUE), after at least one other');
    LEAVE proc;
  END IF;

  -- Rows in pmax mean premake fell behind (or bad data). Alert, then cover them below.
  SET @partman_rows = NULL, @partman_max = NULL;
  SET @partman_q = CONCAT('SELECT COUNT(*), MAX(', v_qcol, ') INTO @partman_rows, @partman_max FROM ', v_fq, ' PARTITION (pmax)');
  PREPARE partman_q FROM @partman_q;
  EXECUTE partman_q;
  DEALLOCATE PREPARE partman_q;
  SET v_pmax_rows = @partman_rows, v_pmax_max = IF(@partman_rows > 0, @partman_max, NULL);
  IF v_pmax_rows > 0 THEN
    CALL _log(p_id, 'check_pmax', 'alert', NULL,
              CONCAT(v_pmax_rows, ' row(s) in pmax, max ', v_col, ' = ', v_pmax_max,
                     '; new partitions will be added to cover them'));
  END IF;

  -- Premake: split pmax into the missing partitions.
  SET v_k = 0, v_list = '';
  IF v_ptype = 'time' THEN
    SET v_t_last = CAST(TRIM(BOTH '''' FROM v_prev_desc) AS DATETIME);
    SET v_t_target = _time_add(_time_floor(NOW(), v_unit), (v_premake + 1) * v_n, v_unit);
    grow: LOOP
      SET v_t_lo = _time_add(v_t_last, v_k * v_n, v_unit);
      IF NOT (v_t_lo < v_t_target OR (v_pmax_max IS NOT NULL AND v_t_lo <= CAST(v_pmax_max AS DATETIME))) THEN
        LEAVE grow;
      END IF;
      IF v_k >= v_maxrun THEN
        SET v_too_many = TRUE;
        LEAVE grow;
      END IF;
      SET v_list = CONCAT(v_list, 'PARTITION ', _qi(_time_name(v_t_lo, v_unit)), ' VALUES LESS THAN (',
                          _time_literal(_time_add(v_t_last, (v_k + 1) * v_n, v_unit), v_ctype), '), ');
      SET v_k = v_k + 1;
    END LOOP;
  ELSE
    SET v_i_last = CAST(v_prev_desc AS SIGNED);
    SET @partman_max = NULL;
    SET @partman_q = CONCAT('SELECT MAX(', v_qcol, ') INTO @partman_max FROM ', v_fq);
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
    SET v_i_max = @partman_max;
    SET v_i_target = (FLOOR(COALESCE(v_i_max, 0) / v_n) + 1 + v_premake) * v_n;
    grow: LOOP
      SET v_i_lo = v_i_last + v_k * v_n;
      IF v_i_lo >= v_i_target THEN
        LEAVE grow;
      END IF;
      IF v_k >= v_maxrun THEN
        SET v_too_many = TRUE;
        LEAVE grow;
      END IF;
      SET v_list = CONCAT(v_list, 'PARTITION ', _qi(CONCAT('p', v_i_lo)), ' VALUES LESS THAN (', v_i_lo + v_n, '), ');
      SET v_k = v_k + 1;
    END LOOP;
  END IF;

  IF v_too_many THEN
    CALL _log(p_id, 'premake', 'alert', NULL,
              CONCAT('more than max_partitions_per_run (', v_maxrun, ') partitions needed; nothing created. ',
                     'Check pmax for bad rows or raise the limit.'));
  ELSEIF v_nparts + v_k > 8192 THEN
    CALL _log(p_id, 'premake', 'alert', NULL,
              CONCAT('would exceed 8192 partitions (', v_nparts, ' + ', v_k, '); nothing created'));
  ELSEIF v_k > 0 THEN
    SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' REORGANIZE PARTITION pmax INTO (', v_list,
                       'PARTITION pmax VALUES LESS THAN (MAXVALUE))');
    CALL _exec(p_id, 'premake', v_sql, p_dry_run, v_ok, v_msg);
  END IF;

  -- Retention: expired partitions, never the last one before pmax.
  IF v_retention IS NOT NULL AND v_retention <> '' THEN
    CALL _parse_interval(v_ptype, v_retention, v_rn, v_runit);
    SET v_nparts = (SELECT COUNT(*) FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL);
    IF v_ptype = 'time' THEN
      SET v_t_cut = _time_add(NOW(), -v_rn, v_runit);
      SET v_drop = (SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION)
                      FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                       AND PARTITION_ORDINAL_POSITION <= v_nparts - 2
                       -- CASE keeps the CAST off other tables' rows, where strict mode makes it an error
                       AND CASE WHEN TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                                 AND PARTITION_ORDINAL_POSITION <= v_nparts - 2
                                THEN CAST(TRIM(BOTH '''' FROM PARTITION_DESCRIPTION) AS DATETIME) END <= v_t_cut);
    ELSEIF v_i_max IS NOT NULL THEN
      SET v_i_cut = v_i_max - v_rn;
      SET v_drop = (SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION)
                      FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                       AND PARTITION_ORDINAL_POSITION <= v_nparts - 2
                       AND CASE WHEN TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                                 AND PARTITION_ORDINAL_POSITION <= v_nparts - 2
                                THEN CAST(PARTITION_DESCRIPTION AS SIGNED) END <= v_i_cut);
    END IF;

    IF v_drop IS NOT NULL AND NOT v_keep THEN
      SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' DROP PARTITION `', REPLACE(v_drop, ',', '`, `'), '`');
      CALL _exec(p_id, 'retention', v_sql, p_dry_run, v_ok, v_msg);
    ELSEIF v_drop IS NOT NULL THEN
      archive: WHILE v_drop <> '' DO
        SET v_part = SUBSTRING_INDEX(v_drop, ',', 1);
        SET v_drop = IF(LOCATE(',', v_drop) > 0, SUBSTRING(v_drop, LOCATE(',', v_drop) + 1), '');
        SET v_archive = LEFT(CONCAT(v_table, '_', v_part), 64);
        SET v_afq = CONCAT(_qi(COALESCE(v_rschema, v_schema)), '.', _qi(v_archive));
        CALL _exec(p_id, 'retention', CONCAT('CREATE TABLE ', v_afq, ' LIKE ', v_fq), p_dry_run, v_ok, v_msg);
        IF v_ok THEN
          CALL _exec(p_id, 'retention', CONCAT('ALTER TABLE ', v_afq, ' REMOVE PARTITIONING'), p_dry_run, v_ok, v_msg);
        END IF;
        IF v_ok THEN
          CALL _exec(p_id, 'retention', CONCAT('ALTER TABLE ', v_fq, ' EXCHANGE PARTITION ', _qi(v_part),
                                               ' WITH TABLE ', v_afq), p_dry_run, v_ok, v_msg);
        END IF;
        IF v_ok THEN
          CALL _exec(p_id, 'retention', CONCAT('ALTER TABLE ', v_fq, ' DROP PARTITION ', _qi(v_part)),
                     p_dry_run, v_ok, v_msg);
        END IF;
        IF NOT v_ok THEN
          LEAVE archive;
        END IF;
      END WHILE archive;
    END IF;
  END IF;

  IF NOT p_dry_run THEN
    UPDATE part_config SET last_run_at = NOW() WHERE id = p_id;
  END IF;
END$$

-- Put a table under management.
--   p_table    'schema.table', empty and unpartitioned, or already partitioned
--              by RANGE COLUMNS(p_column) with pmax VALUES LESS THAN (MAXVALUE) last
--   p_type     'time' (DATE/DATETIME column) or 'id' (integer column)
--   p_interval '1 day', '1 week', '1 month', '1 year' (or daily...), or an integer for id
--   p_premake  partitions to keep ahead of the current one (NULL = 4)
CREATE PROCEDURE create_parent(IN p_table VARCHAR(130), IN p_column VARCHAR(64), IN p_type VARCHAR(8),
                               IN p_interval VARCHAR(32), IN p_premake INT)
BEGIN
  DECLARE v_schema, v_table, v_col, v_method, v_last_name VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_unit VARCHAR(8);
  DECLARE v_expr, v_last_desc, v_fq, v_list, v_sql, v_msg TEXT;
  DECLARE v_premake INT DEFAULT COALESCE(p_premake, 4);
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
      SET v_start = _time_floor(NOW(), v_unit);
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
    VALUES (v_schema, v_table, v_col, v_ctype, p_type, p_interval, v_premake);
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
    VALUES (v_schema, v_table, v_col, v_ctype, p_type, p_interval, v_premake);
    SET v_id = LAST_INSERT_ID();
    CALL _log(v_id, 'create_parent', 'ok', NULL, 'adopted existing partition layout');
    CALL _maintain_one(v_id, FALSE);
    SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
  END IF;
END$$

-- Maintain one table ('schema.table'), or every table with automatic_maintenance = 1 when p_table is NULL.
-- With p_dry_run = TRUE nothing changes; the statements are written to part_log with status dry_run.
CREATE PROCEDURE run_maintenance_table(IN p_table VARCHAR(130), IN p_dry_run BOOL)
proc: BEGIN
  DECLARE v_done BOOL DEFAULT FALSE;
  DECLARE v_id INT UNSIGNED;
  DECLARE v_dry BOOL DEFAULT COALESCE(p_dry_run, FALSE);
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;
  DECLARE cur CURSOR FOR
    SELECT id FROM part_config
     WHERE (p_table IS NULL AND automatic_maintenance = 1)
        OR CONCAT(table_schema, '.', table_name) = REPLACE(p_table, '`', '')
     ORDER BY id;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;

  IF p_table IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM part_config WHERE CONCAT(table_schema, '.', table_name) = REPLACE(p_table, '`', '')) THEN
    CALL _fail(CONCAT('not managed: ', p_table));
  END IF;
  IF GET_LOCK('partman.maintenance', 0) <> 1 THEN
    CALL _log(NULL, 'maintenance', 'skip', NULL, 'another maintenance run holds the lock');
    LEAVE proc;
  END IF;

  OPEN cur;
  tables: LOOP
    FETCH cur INTO v_id;
    IF v_done THEN
      LEAVE tables;
    END IF;
    BEGIN
      -- One broken table must not stop the others.
      DECLARE EXIT HANDLER FOR SQLEXCEPTION
      BEGIN
        GET DIAGNOSTICS CONDITION 1 @partman_errno = MYSQL_ERRNO, @partman_msg = MESSAGE_TEXT;
        CALL _log(v_id, 'maintenance', 'error', NULL, CONCAT('errno ', @partman_errno, ': ', @partman_msg));
      END;
      CALL _maintain_one(v_id, v_dry);
    END;
  END LOOP;
  CLOSE cur;

  SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
  DO RELEASE_LOCK('partman.maintenance');
END$$

CREATE PROCEDURE run_maintenance()
BEGIN
  CALL run_maintenance_table(NULL, FALSE);
END$$

DELIMITER ;

-- Hourly maintenance. Needs event_scheduler=ON, which is off by default.
-- Events are created disabled on replicas, so only the primary runs it.
CREATE EVENT IF NOT EXISTS run_maintenance_event
  ON SCHEDULE EVERY 1 HOUR
  ON COMPLETION PRESERVE
  COMMENT 'mysql_partman: CALL partman.run_maintenance()'
  DO CALL partman.run_maintenance();
