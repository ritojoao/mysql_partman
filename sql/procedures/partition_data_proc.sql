DROP PROCEDURE IF EXISTS partition_data_proc;

DELIMITER $$

-- Move rows into a managed table in batches, one transaction per batch. Explicit and blocking for the caller;
-- never started by maintenance.
--   p_table         the managed table (schema.table)
--   p_source_table  a table with the same columns and a primary key: its rows are copied (or, with
--                   delete_source, moved) into p_table in primary key order, after creating the partitions each
--                   batch needs, so no row ever lands in pmax.
--                   NULL: drain pmax: REORGANIZE slices that create the partitions for the rows waiting in
--                   pmax (batch_size rows, at least, per slice) until pmax is empty.
--   p_options JSON  batch_size (10000), batches (NULL = until done), sleep (0 seconds between batches),
--                   delete_source (false; needs a source table), lock_wait_timeout (the table's setting),
--                   order ('ASC' = by increasing primary key, the default; 'DESC' = by decreasing primary key, so
--                   the rows with the highest keys, normally the newest, move first; case-insensitive; DESC needs
--                   a source table, as a pmax drain can only create partitions upwards)
-- The position is stored in part_config.partition_data_position and partition_data_in_progress stays 1 until
-- the run finishes, also after an error or a stop by batches: run it again with the same arguments (the same
-- order too) to resume.
-- Scheduled maintenance skips the table meanwhile. A batch that fails is rolled back whole. Logged as
-- partition_data. Needs a primary key, without binary, float, enum or set columns in it, on the source.
CREATE PROCEDURE partition_data_proc(IN p_table VARCHAR(130), IN p_source_table VARCHAR(130), IN p_options JSON)
BEGIN
  DECLARE v_id INT UNSIGNED;
  DECLARE v_schema, v_table, v_col, v_src_schema, v_src_table VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch VARCHAR(16);
  DECLARE v_ptype VARCHAR(8);
  DECLARE v_mode VARCHAR(8);
  DECLARE v_order VARCHAR(4) DEFAULT 'ASC';
  DECLARE v_oval JSON;
  DECLARE v_srcname VARCHAR(130);
  DECLARE v_lock VARCHAR(64);
  DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_haspmax, v_pd, v_undo, v_delete TINYINT;
  DECLARE v_lwt, v_size, v_max_batches, v_sleep, v_opt_lwt, v_rows, v_total, v_batches BIGINT;
  DECLARE v_fq, v_src_fq, v_cols, v_pk, v_pkd, v_arr, v_where, v_ctrl_expr, v_qcol, v_errmsg TEXT;
  DECLARE v_isnum VARCHAR(64);
  DECLARE v_npk INT;
  DECLARE v_pos, v_lower, v_upper JSON;
  DECLARE v_cmax, v_prev VARCHAR(64);
  DECLARE v_in_txn, v_started, v_finished BOOL DEFAULT FALSE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_errmsg = MESSAGE_TEXT;
    IF v_in_txn THEN
      ROLLBACK;
    END IF;
    CALL _tz_leave(v_old_tz);
    SET SESSION lock_wait_timeout = v_old_lwt;
    IF v_lock IS NOT NULL THEN
      DO RELEASE_LOCK(v_lock);
    END IF;
    IF v_started THEN
      CALL _log(v_id, 'partition_data', 'error', NULL, v_errmsg);
    END IF;
    IF v_errmsg LIKE 'partman: %' THEN
      RESIGNAL;
    ELSE
      CALL _fail(CONCAT('batch failed, rolled back: ', v_errmsg));
    END IF;
  END;

  SET @partman_run_id = NULL;
  SET v_id = _config_id(p_table);
  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  CALL _option_keys(p_options, 'batch_size,batches,sleep,delete_source,lock_wait_timeout,order');
  CALL _option_int(p_options, 'batch_size', 10000, 1, 10000000, FALSE, v_size);
  CALL _option_int(p_options, 'batches', NULL, 1, 2147483647, TRUE, v_max_batches);
  CALL _option_int(p_options, 'sleep', 0, 0, 3600, FALSE, v_sleep);
  CALL _option_int(p_options, 'lock_wait_timeout', NULL, 1, 3600, TRUE, v_opt_lwt);
  CALL _option_bool(p_options, 'delete_source', 0, FALSE, v_delete);
  IF p_source_table IS NULL AND v_delete THEN
    CALL _fail('option delete_source needs a source table');
  END IF;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.order') THEN
    SET v_oval = JSON_EXTRACT(p_options, '$.order');
    IF JSON_TYPE(v_oval) = 'STRING' AND LOWER(JSON_UNQUOTE(v_oval)) IN ('asc', 'desc') THEN
      SET v_order = UPPER(JSON_UNQUOTE(v_oval));
    ELSEIF JSON_TYPE(v_oval) <> 'NULL' THEN
      CALL _fail('option order must be ''ASC'' or ''DESC''');
    END IF;
  END IF;
  IF p_source_table IS NULL AND v_order = 'DESC' THEN
    CALL _fail('option order DESC needs a source table: pmax is drained from the oldest value, partitions are created upwards');
  END IF;

  SELECT table_schema, table_name, control_column, control_type, partition_type, partition_method, epoch, has_pmax,
         lock_wait_timeout, partition_data_in_progress, undo_in_progress, partition_data_position
    INTO v_schema, v_table, v_col, v_ctype, v_ptype, v_pm, v_epoch, v_haspmax,
         v_lwt, v_pd, v_undo, v_pos
    FROM part_config WHERE id = v_id;
  SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table)), v_qcol = _qi(v_col),
      v_mode = IF(p_source_table IS NULL, 'pmax', 'source'),
      v_lock = CONCAT('partman_data_', v_id);
  IF v_undo THEN
    CALL _fail('undo_partition_proc has not finished on this table');
  END IF;

  IF p_source_table IS NOT NULL THEN
    IF LOCATE('.', p_source_table) = 0 THEN
      CALL _fail('source table must be schema-qualified, e.g. app.events');
    END IF;
    SET v_src_schema = REPLACE(SUBSTRING_INDEX(p_source_table, '.', 1), '`', ''),
        v_src_table = REPLACE(SUBSTRING(p_source_table, LOCATE('.', p_source_table) + 1), '`', '');
    IF NOT EXISTS (SELECT 1 FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = v_src_schema AND TABLE_NAME = v_src_table AND TABLE_TYPE = 'BASE TABLE') THEN
      CALL _fail(CONCAT('source table not found: ', p_source_table));
    END IF;
    IF v_src_schema = v_schema AND v_src_table = v_table THEN
      CALL _fail('the source table is the managed table itself');
    END IF;
    SET v_srcname = CONCAT(v_src_schema, '.', v_src_table),
        v_src_fq = CONCAT(_qi(v_src_schema), '.', _qi(v_src_table));
    CALL _pk_columns(v_src_schema, v_src_table, v_pk, v_pkd, v_arr, v_isnum, v_npk);
    CALL _move_columns(v_src_schema, v_src_table, v_schema, v_table, v_cols);
    SET v_ctrl_expr = IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), CONCAT('HEX(MAX(', v_qcol, '))'), CONCAT('MAX(', v_qcol, ')'));
  ELSEIF NOT v_haspmax THEN
    CALL _fail('the table has no pmax partition (has_pmax = 0); there is nothing to drain');
  END IF;

  IF NOT COALESCE(GET_LOCK(v_lock, 0), 0) THEN
    CALL _fail('another partition_data_proc or undo_partition_proc is running for this table');
  END IF;

  -- Resume an unfinished run, or start one.
  SET v_lower = NULL, v_total = 0, v_batches = 0;
  IF v_pd AND v_pos IS NOT NULL THEN
    IF JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.mode')) <> v_mode THEN
      CALL _fail(CONCAT('an unfinished ', JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.mode')), ' run exists; finish it first'));
    END IF;
    IF v_mode = 'source' THEN
      IF JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.source')) <> v_srcname THEN
        CALL _fail(CONCAT('an unfinished run copies from ', JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.source'))));
      END IF;
      -- a position written before the option existed has no order: it is ASC
      IF COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.order')), 'ASC') <> v_order THEN
        CALL _fail(CONCAT('an unfinished run pages in ', COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.order')), 'ASC'),
                          ' order; run it again with option order ', COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.order')), 'ASC')));
      END IF;
      IF JSON_TYPE(JSON_EXTRACT(v_pos, '$.key')) = 'ARRAY' THEN
        SET v_lower = JSON_EXTRACT(v_pos, '$.key');
      END IF;
      SET v_total = COALESCE(CAST(JSON_EXTRACT(v_pos, '$.rows') AS SIGNED), 0);
    END IF;
    SET v_started = TRUE;
    CALL _log(v_id, 'partition_data', 'ok', NULL, CONCAT('resumed after ', v_total, ' rows'));
  ELSE
    UPDATE part_config
       SET partition_data_in_progress = 1,
           partition_data_position = IF(v_mode = 'source', JSON_OBJECT('mode', 'source', 'source', v_srcname, 'order', v_order, 'key', NULL, 'rows', 0),
                                                           JSON_OBJECT('mode', 'pmax', 'slices', 0))
     WHERE id = v_id;
    SET v_started = TRUE;
    CALL _log(v_id, 'partition_data', 'ok', NULL,
              IF(v_mode = 'source', CONCAT('started: copy from ', v_srcname, IF(v_order = 'DESC', ' in descending key order', ''), IF(v_delete, ', deleting from the source', '')),
                                    'started: drain pmax'));
  END IF;

  -- partitions are computed in the time zone of the table
  CALL _tz_enter(v_id);
  SET SESSION lock_wait_timeout = COALESCE(v_opt_lwt, v_lwt);

  IF v_mode = 'source' THEN
    copy: LOOP
      CALL _batch_range(v_src_fq, v_pk, v_pkd, v_arr, v_isnum, v_order, v_lower, v_size, v_ctrl_expr, v_where, v_upper, v_cmax);
      IF v_upper IS NULL THEN
        SET v_finished = TRUE;
        LEAVE copy;
      END IF;
      IF v_max_batches IS NOT NULL AND v_batches >= v_max_batches THEN
        LEAVE copy;
      END IF;
      -- the partitions for the batch, before its transaction: DDL commits
      IF v_cmax IS NOT NULL THEN
        IF v_ptype = 'time' THEN
          CALL _create_until(v_id, 'time', _value_to_time(v_cmax, v_pm, v_epoch), NULL, TRUE);
        ELSE
          CALL _create_until(v_id, 'id', NULL, CAST(v_cmax AS SIGNED), TRUE);
        END IF;
      END IF;
      SET v_in_txn = TRUE;
      START TRANSACTION;
      CALL _batch_copy(v_src_fq, v_fq, v_cols, v_pk, v_where, v_delete, v_rows);
      SET v_total = v_total + v_rows, v_batches = v_batches + 1, v_lower = v_upper;
      UPDATE part_config
         SET partition_data_position = JSON_OBJECT('mode', 'source', 'source', v_srcname, 'order', v_order, 'key', v_upper, 'rows', v_total)
       WHERE id = v_id;
      COMMIT;
      SET v_in_txn = FALSE;
      CALL _log(v_id, 'partition_data', 'ok', NULL,
                CONCAT('batch ', v_batches, ': ', v_rows, ' rows, ', v_total, ' in total, up to key ', v_upper));
      IF v_sleep > 0 THEN
        DO SLEEP(v_sleep);
      END IF;
    END LOOP;
  ELSE
    -- Slices: the partitions up to the value batch_size rows into pmax (in control order), or up to its last
    -- value. The REORGANIZE moves every row that falls into the new partitions out of pmax.
    SET v_prev = NULL;
    drain: LOOP
      SET @partman_cmax = NULL;
      SET @partman_q = CONCAT('SELECT ', IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), CONCAT('HEX(', v_qcol, ')'), v_qcol),
                              ' INTO @partman_cmax FROM ', v_fq, ' PARTITION (pmax) ORDER BY ', v_qcol,
                              ' LIMIT 1 OFFSET ', v_size - 1);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      IF @partman_cmax IS NULL THEN
        SET @partman_q = CONCAT('SELECT ', IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), CONCAT('HEX(MAX(', v_qcol, '))'), CONCAT('MAX(', v_qcol, ')')),
                                ' INTO @partman_cmax FROM ', v_fq, ' PARTITION (pmax)');
        PREPARE partman_q FROM @partman_q;
        EXECUTE partman_q;
        DEALLOCATE PREPARE partman_q;
      END IF;
      IF @partman_cmax IS NULL THEN
        SET v_finished = TRUE;
        LEAVE drain;
      END IF;
      IF v_max_batches IS NOT NULL AND v_batches >= v_max_batches THEN
        LEAVE drain;
      END IF;
      SET v_cmax = CAST(@partman_cmax AS CHAR);
      IF v_prev IS NOT NULL AND v_cmax = v_prev THEN
        CALL _fail('pmax did not shrink after a slice; stopped');
      END IF;
      SET v_prev = v_cmax;
      IF v_ptype = 'time' THEN
        CALL _create_until(v_id, 'time', _value_to_time(v_cmax, v_pm, v_epoch), NULL, TRUE);
      ELSE
        CALL _create_until(v_id, 'id', NULL, CAST(v_cmax AS SIGNED), TRUE);
      END IF;
      SET v_batches = v_batches + 1;
      UPDATE part_config SET partition_data_position = JSON_OBJECT('mode', 'pmax', 'slices', v_batches) WHERE id = v_id;
      CALL _log(v_id, 'partition_data', 'ok', NULL, CONCAT('slice ', v_batches, ': partitions created up to ', v_cmax));
      IF v_sleep > 0 THEN
        DO SLEEP(v_sleep);
      END IF;
    END LOOP;
  END IF;

  IF v_finished THEN
    UPDATE part_config SET partition_data_in_progress = 0, partition_data_position = NULL WHERE id = v_id;
    CALL _log(v_id, 'partition_data', 'ok', NULL,
              IF(v_mode = 'source', CONCAT('done: ', v_total, ' rows'), 'done: pmax is empty'));
  ELSE
    CALL _log(v_id, 'partition_data', 'ok', NULL,
              CONCAT('stopped after ', v_batches, ' batches (option batches); run again to resume'));
  END IF;
  CALL _tz_leave(v_old_tz);
  SET SESSION lock_wait_timeout = v_old_lwt;
  DO RELEASE_LOCK(v_lock);
END$$

DELIMITER ;
