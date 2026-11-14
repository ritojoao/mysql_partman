DROP PROCEDURE IF EXISTS undo_partition_proc;

DELIMITER $$

-- Take the partitioning off a managed table in batches: move the rows into an unpartitioned table with the same
-- columns, one transaction per batch, oldest partition first, and drop each partition once it is empty. At the
-- end the (empty) table gets REMOVE PARTITIONING, a metadata change, and the part_config row is deleted.
--   p_table         the managed table (schema.table)
--   p_target_table  the unpartitioned destination, same columns; the table needs a primary key. NULL is for a
--                   table without rows: REMOVE PARTITIONING at once, nothing to move.
--   p_options JSON  batch_size (10000), batches (NULL = until done), sleep (0 seconds between batches),
--                   keep_partitions (false: true = leave the emptied table partitioned, only unmanage it),
--                   delete_source (true, the only value: the rows leave the table), lock_wait_timeout,
--                   ignored_columns (NULL = none; a JSON array of column names: these columns are not moved, so the target's
--                   column takes its default, and they may exist on only one of the two tables; refused: a name found on neither
--                   table, the control column and any primary key column; has no effect without rows to move),
--                   max_threads_running, max_history_length, max_applier_queue and max_wait: the load limits of
--                   partition_data_proc, with the same meaning and messages (NULL = off; max_wait 60 seconds). Before each
--                   batch the load and the external throttle flag (partman.throttle_set) are read; a pause longer than max_wait
--                   stops the run before the batch, as when batches is reached, and logs
--                   'paused: <status> <value> > <limit> for <n> s, run stopped'
--                   dry_run (false: true = return the plan in partman_result, move nothing, mark nothing, log one dry_run row)
-- undo_in_progress stays 1 until the run finishes, also after an error or a stop by batches: run it again to
-- resume. Scheduled maintenance skips the table meanwhile. Stop the writers first: rows that arrive after a
-- partition was emptied are found by the final check, which then stops with an error and keeps the table.
CREATE PROCEDURE undo_partition_proc(IN p_table VARCHAR(261), IN p_target_table VARCHAR(261), IN p_options JSON)
undo_main: BEGIN
  DECLARE v_id INT UNSIGNED;
  DECLARE v_schema, v_table, v_tgt_schema, v_tgt_table, v_part VARCHAR(64);
  DECLARE v_lock VARCHAR(64);
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_lwt, v_size, v_max_batches, v_sleep, v_opt_lwt, v_rows, v_total, v_batches, v_ord, v_max_thr, v_max_hist, v_max_app, v_max_wait BIGINT;
  DECLARE v_pd, v_undo, v_delete, v_keep, v_empty TINYINT;
  DECLARE v_fq, v_tgt_fq, v_from, v_cols, v_pk, v_pkd, v_arr, v_where, v_errmsg, v_msg TEXT;
  DECLARE v_isnum VARCHAR(64);
  DECLARE v_npk INT;
  DECLARE v_upper JSON;
  DECLARE v_cmax VARCHAR(64);
  DECLARE v_pause VARCHAR(255);
  DECLARE v_ign, v_ig_name TEXT;
  DECLARE v_ig_arr JSON;
  DECLARE v_ig_i INT;
  DECLARE v_in_txn, v_started, v_stop, v_ok BOOL DEFAULT FALSE;
  DECLARE v_errno INT;
  DECLARE v_dry BOOL DEFAULT FALSE;
  DECLARE v_est BIGINT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_errmsg = MESSAGE_TEXT;
    IF v_errmsg NOT LIKE 'partman: %' THEN
      SET v_errmsg = CONCAT('errno ', v_errno, ': ', v_errmsg);
    END IF;
    IF v_in_txn THEN
      ROLLBACK;
    END IF;
    SET SESSION lock_wait_timeout = v_old_lwt;
    IF v_lock IS NOT NULL THEN
      DO RELEASE_LOCK(v_lock);
    END IF;
    IF v_started THEN
      CALL _log(v_id, 'undo', 'error', NULL, v_errmsg);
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
  CALL _option_keys(p_options, 'batch_size,batches,sleep,delete_source,keep_partitions,lock_wait_timeout,ignored_columns,max_threads_running,max_history_length,max_applier_queue,max_wait,dry_run');
  CALL _option_int(p_options, 'batch_size', 10000, 1, 10000000, FALSE, v_size);
  CALL _option_int(p_options, 'batches', NULL, 1, 2147483647, TRUE, v_max_batches);
  CALL _option_int(p_options, 'sleep', 0, 0, 3600, FALSE, v_sleep);
  CALL _option_int(p_options, 'lock_wait_timeout', NULL, 1, 3600, TRUE, v_opt_lwt);
  CALL _option_bool(p_options, 'delete_source', 1, FALSE, v_delete);
  CALL _option_bool(p_options, 'keep_partitions', 0, FALSE, v_keep);
  CALL _option_bool(p_options, 'dry_run', 0, FALSE, v_dry);
  CALL _option_int(p_options, 'max_threads_running', NULL, 1, 2147483647, TRUE, v_max_thr);
  CALL _option_int(p_options, 'max_history_length', NULL, 1, 2147483647, TRUE, v_max_hist);
  CALL _option_int(p_options, 'max_applier_queue', NULL, 1, 2147483647, TRUE, v_max_app);
  CALL _option_int(p_options, 'max_wait', 60, 0, 86400, FALSE, v_max_wait);
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.ignored_columns') THEN
    SET v_ig_arr = JSON_EXTRACT(p_options, '$.ignored_columns');
    IF JSON_TYPE(v_ig_arr) = 'ARRAY' THEN
      SET v_ig_i = 0;
      WHILE v_ig_i < JSON_LENGTH(v_ig_arr) DO
        IF JSON_TYPE(JSON_EXTRACT(v_ig_arr, CONCAT('$[', v_ig_i, ']'))) <> 'STRING' THEN
          CALL _fail('option ignored_columns must be a JSON array of column names');
        END IF;
        SET v_ig_name = JSON_UNQUOTE(JSON_EXTRACT(v_ig_arr, CONCAT('$[', v_ig_i, ']')));
        IF v_ig_name = '' OR LOCATE(',', v_ig_name) > 0 OR CHAR_LENGTH(v_ig_name) > 64 THEN
          CALL _fail(CONCAT('invalid ignored column name: ', LEFT(v_ig_name, 40)));
        END IF;
        SET v_ign = CONCAT_WS(',', v_ign, v_ig_name), v_ig_i = v_ig_i + 1;
      END WHILE;
    ELSEIF JSON_TYPE(v_ig_arr) <> 'NULL' THEN
      CALL _fail('option ignored_columns must be a JSON array of column names');
    END IF;
  END IF;
  IF NOT v_delete THEN
    CALL _fail('option delete_source cannot be false: undo moves the rows out of the table');
  END IF;

  SELECT table_schema, table_name, lock_wait_timeout, partition_data_in_progress, undo_in_progress
    INTO v_schema, v_table, v_lwt, v_pd, v_undo
    FROM part_config WHERE id = v_id;
  SET v_lwt = LEAST(GREATEST(v_lwt, 1), 3600);
  SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table)), v_lock = CONCAT('partman_data_', v_id);
  IF v_pd THEN
    CALL _fail('partition_data_proc has not finished on this table');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.PARTITIONS
                  WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL) THEN
    CALL _fail(CONCAT('table is not partitioned: ', p_table));
  END IF;

  IF NOT v_dry AND NOT COALESCE(GET_LOCK(v_lock, 0), 0) THEN
    CALL _fail('another partition_data_proc or undo_partition_proc is running for this table');
  END IF;
  -- read the flags again under the lock: another run may have changed them since the first read
  SELECT partition_data_in_progress, undo_in_progress INTO v_pd, v_undo FROM part_config WHERE id = v_id;
  IF v_pd THEN
    CALL _fail('partition_data_proc has not finished on this table');
  END IF;

  SET @partman_rows = NULL;
  SET @partman_q = CONCAT('SELECT NOT EXISTS (SELECT 1 FROM ', v_fq, ' LIMIT 1) INTO @partman_rows');
  PREPARE partman_q FROM @partman_q;
  EXECUTE partman_q;
  DEALLOCATE PREPARE partman_q;
  SET v_empty = @partman_rows;

  IF p_target_table IS NULL THEN
    IF NOT v_empty THEN
      CALL _fail('target table required: the table has rows to move');
    END IF;
  ELSE
    CALL _split_name(p_target_table, v_tgt_schema, v_tgt_table);
    IF v_tgt_schema IS NULL THEN
      CALL _fail('target table must be schema-qualified, e.g. app.events_plain');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = v_tgt_schema AND TABLE_NAME = v_tgt_table AND TABLE_TYPE = 'BASE TABLE') THEN
      CALL _fail(CONCAT('target table not found: ', p_target_table));
    END IF;
    IF v_tgt_schema = v_schema AND v_tgt_table = v_table THEN
      CALL _fail('the target table is the managed table itself');
    END IF;
    IF EXISTS (SELECT 1 FROM information_schema.PARTITIONS
                WHERE TABLE_SCHEMA = v_tgt_schema AND TABLE_NAME = v_tgt_table AND PARTITION_NAME IS NOT NULL) THEN
      CALL _fail('the target table must not be partitioned');
    END IF;
    SET v_tgt_fq = CONCAT(_qi(v_tgt_schema), '.', _qi(v_tgt_table));
    IF NOT v_empty THEN
      CALL _pk_columns(v_schema, v_table, v_pk, v_pkd, v_arr, v_isnum, v_npk);
      CALL _move_columns(v_schema, v_table, v_tgt_schema, v_tgt_table, v_ign, v_cols);
    END IF;
  END IF;

  IF v_dry THEN
    -- the plan only: no row moves, no partition goes, no flag is set
    SET v_est = COALESCE((SELECT SUM(TABLE_ROWS) FROM information_schema.PARTITIONS
                           WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                             AND PARTITION_NAME IS NOT NULL AND (SUBPARTITION_NAME IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1)), 0);
    SET v_msg = IF(v_empty, 'the table is empty, nothing to move',
                   CONCAT(IF(v_undo, 'an unfinished run would resume; ', ''), 'move about ', v_est, ' rows into ', v_tgt_schema, '.', v_tgt_table,
                          ', ', v_size, ' rows per batch, about ', CEILING(v_est / v_size), ' batches, oldest partition first'));
    DROP TEMPORARY TABLE IF EXISTS partman_result;
    CREATE TEMPORARY TABLE partman_result (
      action    VARCHAR(32) NOT NULL,
      statement LONGTEXT NULL,
      message   TEXT NULL
    );
    INSERT INTO partman_result VALUES ('undo', NULL, v_msg);
    IF NOT v_empty THEN
      INSERT INTO partman_result VALUES ('undo',
        CONCAT('INSERT INTO ', v_tgt_fq, ' (', v_cols, ') SELECT ', v_cols, ' FROM ', v_fq, ' PARTITION (<partition>) WHERE <batch> ORDER BY ', v_pk),
        'one statement per batch, each followed by the delete of the same rows');
    END IF;
    IF NOT v_keep THEN
      INSERT INTO partman_result
      SELECT 'undo', CONCAT('ALTER TABLE ', v_fq, ' DROP PARTITION ', _qi(PARTITION_NAME)), 'when the partition is empty'
        FROM information_schema.PARTITIONS
       WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
         AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1)
       ORDER BY PARTITION_ORDINAL_POSITION;
    END IF;
    IF NOT v_keep THEN
      INSERT INTO partman_result VALUES ('undo', CONCAT('ALTER TABLE ', v_fq, ' REMOVE PARTITIONING'), 'at the end, when the table is empty');
    END IF;
    CALL _log(v_id, 'undo', 'dry_run', NULL, v_msg);
    CALL _emit_result(NULL);
    LEAVE undo_main;
  END IF;

  IF v_undo THEN
    CALL _log(v_id, 'undo', 'ok', NULL, 'resumed');
  ELSE
    UPDATE part_config SET undo_in_progress = 1 WHERE id = v_id;
    CALL _log(v_id, 'undo', 'ok', NULL,
              IF(v_empty, 'started: the table is empty, nothing to move',
                          CONCAT('started: move rows into ', v_tgt_schema, '.', v_tgt_table)));
  END IF;
  SET v_started = TRUE;
  SET SESSION lock_wait_timeout = COALESCE(v_opt_lwt, v_lwt);

  SET v_total = 0, v_batches = 0, v_ord = 1;
  IF NOT v_empty THEN
    parts: LOOP
      SET v_part = (SELECT PARTITION_NAME FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_ORDINAL_POSITION = v_ord
                       AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1));
      IF v_part IS NULL THEN
        LEAVE parts;
      END IF;
      SET v_from = CONCAT(v_fq, ' PARTITION (', _qi(v_part), ')');
      moves: LOOP
        CALL _batch_range(v_from, v_pk, v_pkd, v_arr, v_isnum, 'ASC', NULL, v_size, NULL, v_where, v_upper, v_cmax);
        IF v_upper IS NULL THEN
          LEAVE moves;
        END IF;
        IF v_max_batches IS NOT NULL AND v_batches >= v_max_batches THEN
          SET v_stop = TRUE;
          LEAVE parts;
        END IF;
        CALL _load_wait(v_max_thr, v_max_hist, v_max_app, v_max_wait, v_pause);
        IF v_pause IS NOT NULL THEN
          SET v_stop = TRUE;
          LEAVE parts;
        END IF;
        SET v_in_txn = TRUE;
        START TRANSACTION;
        CALL _batch_copy(v_from, v_tgt_fq, v_cols, v_pk, v_where, TRUE, v_rows);
        COMMIT;
        SET v_in_txn = FALSE;
        SET v_total = v_total + v_rows, v_batches = v_batches + 1;
        CALL _log(v_id, 'undo', 'ok', NULL,
                  CONCAT('batch ', v_batches, ': ', v_rows, ' rows from ', v_part, ', ', v_total, ' in total'));
        IF v_sleep > 0 THEN
          DO SLEEP(v_sleep);
        END IF;
      END LOOP moves;
      -- the partition is empty: drop it, except the last one (a table cannot have none) or when kept
      IF NOT v_keep AND (SELECT COUNT(*) FROM information_schema.PARTITIONS
                          WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
                            AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1)) > 1 THEN
        CALL _exec(v_id, 'undo', CONCAT('ALTER TABLE ', v_fq, ' DROP PARTITION ', _qi(v_part)), FALSE, v_ok, v_msg);
        IF NOT v_ok THEN
          CALL _fail(v_msg);
        END IF;
      ELSE
        SET v_ord = v_ord + 1;
      END IF;
    END LOOP parts;
  END IF;

  IF v_pause IS NOT NULL THEN
    CALL _log(v_id, 'undo', 'ok', NULL, CONCAT('paused: ', v_pause, ', run stopped'));
  ELSEIF v_stop THEN
    CALL _log(v_id, 'undo', 'ok', NULL, CONCAT('stopped after ', v_batches, ' batches (option batches); run again to resume'));
  ELSE
    SET @partman_rows = NULL;
    SET @partman_q = CONCAT('SELECT NOT EXISTS (SELECT 1 FROM ', v_fq, ' LIMIT 1) INTO @partman_rows');
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
    IF NOT @partman_rows THEN
      CALL _fail('rows arrived while moving; stop the writers and run again');
    END IF;
    IF NOT v_keep THEN
      CALL _exec(v_id, 'undo', CONCAT('ALTER TABLE ', v_fq, ' REMOVE PARTITIONING'), FALSE, v_ok, v_msg);
      IF NOT v_ok THEN
        CALL _fail(v_msg);
      END IF;
    END IF;
    CALL _log(v_id, 'undo', 'ok', NULL,
              CONCAT('done: ', v_total, ' rows moved in this run; ', IF(v_keep, 'partitions kept', 'partitioning removed'),
                     '; removed from part_config'));
    UPDATE part_async_queue SET status = 'cancelled', finished_at = NOW(), message = 'table no longer managed'
     WHERE table_schema = v_schema AND table_name = v_table AND status IN ('pending', 'running');
    DELETE FROM part_config WHERE id = v_id;
  END IF;
  SET SESSION lock_wait_timeout = v_old_lwt;
  DO RELEASE_LOCK(v_lock);
END$$

DELIMITER ;
