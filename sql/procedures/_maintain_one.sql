DROP PROCEDURE IF EXISTS _maintain_one;

DELIMITER $$

-- Premake, pmax check and retention for one managed table.
-- Sets maintenance_last_run to NOW(), or to NULL when a step failed (not in a dry run).
--   p_analyze  1/0 or NULL = follow analyze_new_partition, then the setting (ANALYZE itself is not done yet)
CREATE PROCEDURE _maintain_one(IN p_id INT UNSIGNED, IN p_analyze TINYINT, IN p_dry_run BOOL)
proc: BEGIN
  DECLARE v_schema, v_table, v_col, v_rschema, v_last_name, v_part, v_archive VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_ptype, v_unit, v_runit VARCHAR(8);
  DECLARE v_interval, v_retention VARCHAR(32);
  DECLARE v_premake, v_maxrun, v_lwt INT UNSIGNED;
  DECLARE v_keep, v_infinite, v_anp TINYINT;
  DECLARE v_analyze BOOL;
  DECLARE v_failed BOOL DEFAULT FALSE;
  DECLARE v_n, v_rn, v_k, v_nparts, v_pmax_rows, v_offset BIGINT;
  DECLARE v_fq, v_afq, v_qcol, v_list, v_sql, v_msg, v_last_desc, v_prev_desc, v_drop TEXT;
  DECLARE v_pmax_max VARCHAR(64);
  DECLARE v_too_many, v_ok BOOL DEFAULT FALSE;
  DECLARE v_t_last, v_t_target, v_t_lo, v_t_cut, v_t_ref DATETIME;
  DECLARE v_i_last, v_i_target, v_i_lo, v_i_max, v_i_cut BIGINT;

  SELECT table_schema, table_name, control_column, control_type, partition_type, partition_interval,
         premake, retention, retention_keep_table, retention_schema, max_partitions_per_run, lock_wait_timeout,
         offset_id, infinite_time_partitions, analyze_new_partition
    INTO v_schema, v_table, v_col, v_ctype, v_ptype, v_interval,
         v_premake, v_retention, v_keep, v_rschema, v_maxrun, v_lwt,
         v_offset, v_infinite, v_anp
    FROM part_config WHERE id = p_id;
  SET v_analyze = COALESCE(p_analyze, v_anp, _setting('analyze') = 'on');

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
    IF NOT p_dry_run THEN
      UPDATE part_config SET maintenance_last_run = NULL WHERE id = p_id;
    END IF;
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
    IF v_infinite THEN
      SET v_t_ref = NOW();
    ELSE
      -- Premake from the newest row; an empty table gets nothing new.
      SET @partman_max = NULL;
      SET @partman_q = CONCAT('SELECT MAX(', v_qcol, ') INTO @partman_max FROM ', v_fq);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      SET v_t_ref = CAST(@partman_max AS DATETIME);
    END IF;
    IF v_t_ref IS NULL THEN
      SET v_t_target = v_t_last;
    ELSE
      SET v_t_target = _time_add(_time_floor(v_t_ref, v_n, v_unit), (v_premake + 1) * v_n, v_unit);
    END IF;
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
    SET v_i_target = v_offset + (FLOOR((COALESCE(v_i_max, 0) - v_offset) / v_n) + 1 + v_premake) * v_n;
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
    IF NOT v_ok THEN
      SET v_failed = TRUE;
    END IF;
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
      IF NOT v_ok THEN
        SET v_failed = TRUE;
      END IF;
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
          SET v_failed = TRUE;
          LEAVE archive;
        END IF;
      END WHILE archive;
    END IF;
  END IF;

  IF NOT p_dry_run THEN
    UPDATE part_config SET maintenance_last_run = IF(v_failed, NULL, NOW()) WHERE id = p_id;
  END IF;
END$$

DELIMITER ;
