DROP PROCEDURE IF EXISTS partition_data_async;

DELIMITER $$

-- Queue a drain of pmax (the catch-all partition) to run in the background, the equivalent of pg_partman's
-- partition_data_async. Returns one row, in a result set and in partman.partman_result: job_id, status ('pending').
-- The job is worked off by _async_worker, which the event partition_data_async_event runs every minute once it is
-- enabled, or which you run with partition_data_async_run(). Watch the job in the table part_async_queue.
--   p_table         the managed table (schema.table)
--   p_options JSON  the options of partition_data_proc that apply to a pmax drain: batch_size, batches, sleep,
--                   lock_wait_timeout, method, stage_table, allow_triggers, analyze, max_threads_running,
--                   max_history_length, max_applier_queue, max_wait. A run that stops early (batches, max_wait)
--                   leaves the job pending and the next run resumes it. NULL = the defaults.
-- One pending or running job per table at a time. Logged as partition_data.
CREATE PROCEDURE partition_data_async(IN p_table VARCHAR(261), IN p_options JSON)
BEGIN
  DECLARE v_id INT UNSIGNED;
  DECLARE v_schema, v_table VARCHAR(64);
  DECLARE v_job, v_other BIGINT UNSIGNED;
  DECLARE v_int BIGINT;
  DECLARE v_flag, v_allow_trg, v_haspmax, v_undo TINYINT;
  DECLARE v_mval, v_sval JSON;
  DECLARE v_method VARCHAR(12) DEFAULT 'reorganize';
  DECLARE v_pm VARCHAR(32);
  DECLARE v_stage_given BOOL DEFAULT FALSE;
  DECLARE v_locked BOOL DEFAULT FALSE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF v_locked THEN
      DO RELEASE_LOCK('partman.async_queue');
    END IF;
    RESIGNAL;
  END;

  SET v_id = _config_id(p_table);
  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  CALL _option_keys(p_options, 'batch_size,batches,sleep,lock_wait_timeout,method,stage_table,allow_triggers,analyze,max_threads_running,max_history_length,max_applier_queue,max_wait');
  CALL _option_int(p_options, 'batch_size', 10000, 1, 10000000, FALSE, v_int);
  CALL _option_int(p_options, 'batches', NULL, 1, 2147483647, TRUE, v_int);
  CALL _option_int(p_options, 'sleep', 0, 0, 3600, FALSE, v_int);
  CALL _option_int(p_options, 'lock_wait_timeout', NULL, 1, 3600, TRUE, v_int);
  CALL _option_int(p_options, 'max_wait', 60, 0, 86400, FALSE, v_int);
  CALL _option_int(p_options, 'max_threads_running', NULL, 1, 2147483647, TRUE, v_int);
  CALL _option_int(p_options, 'max_history_length', NULL, 1, 2147483647, TRUE, v_int);
  CALL _option_int(p_options, 'max_applier_queue', NULL, 1, 2147483647, TRUE, v_int);
  CALL _option_bool(p_options, 'analyze', 0, FALSE, v_flag);
  CALL _option_bool(p_options, 'allow_triggers', 0, FALSE, v_allow_trg);
  -- the same cheap checks as partition_data_proc, so that a bad combination is refused now and not when the job runs
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.method') THEN
    SET v_mval = JSON_EXTRACT(p_options, '$.method');
    IF JSON_TYPE(v_mval) = 'STRING' AND LOWER(JSON_UNQUOTE(v_mval)) IN ('reorganize', 'stage') THEN
      SET v_method = LOWER(JSON_UNQUOTE(v_mval));
    ELSEIF JSON_TYPE(v_mval) <> 'NULL' THEN
      CALL _fail('option method must be ''reorganize'' or ''stage''');
    END IF;
  END IF;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.stage_table') THEN
    SET v_sval = JSON_EXTRACT(p_options, '$.stage_table');
    IF JSON_TYPE(v_sval) = 'STRING' AND CHAR_LENGTH(JSON_UNQUOTE(v_sval)) BETWEEN 1 AND 64 THEN
      SET v_stage_given = TRUE;
    ELSEIF JSON_TYPE(v_sval) <> 'NULL' THEN
      CALL _fail('option stage_table must be a table name of 1 to 64 characters');
    END IF;
  END IF;
  IF v_stage_given AND v_method <> 'stage' THEN
    CALL _fail('option stage_table needs a pmax drain with option method stage');
  END IF;
  IF v_allow_trg AND v_method <> 'stage' THEN
    CALL _fail('option allow_triggers needs a pmax drain with option method stage');
  END IF;

  SELECT table_schema, table_name, partition_method, has_pmax, undo_in_progress INTO v_schema, v_table, v_pm, v_haspmax, v_undo
    FROM part_config WHERE id = v_id;
  IF v_undo THEN
    CALL _fail('undo_partition_proc has not finished on this table');
  END IF;
  IF NOT v_haspmax THEN
    CALL _fail('the table has no pmax partition (has_pmax = 0); there is nothing to drain');
  END IF;
  IF v_pm = 'range_columns_custom' AND v_method = 'stage' THEN
    CALL _fail('option method stage is not supported with time_encoder and time_decoder');
  END IF;

  -- one lock, so two callers cannot both pass the check below
  IF COALESCE(GET_LOCK('partman.async_queue', 5), 0) <> 1 THEN
    CALL _fail('could not take the lock of the async queue; try again');
  END IF;
  SET v_locked = TRUE;
  SET v_other = (SELECT id FROM part_async_queue
                  WHERE table_schema = v_schema AND table_name = v_table AND status IN ('pending', 'running')
                  ORDER BY id LIMIT 1);
  IF v_other IS NOT NULL THEN
    CALL _fail(CONCAT('async job ', v_other, ' is already pending or running for this table'));
  END IF;
  INSERT INTO part_async_queue (table_schema, table_name, options, status)
  VALUES (v_schema, v_table, p_options, 'pending');
  SET v_job = LAST_INSERT_ID();
  DO RELEASE_LOCK('partman.async_queue');
  SET v_locked = FALSE;

  CALL _log(v_id, 'partition_data', 'ok', NULL, CONCAT('async job ', v_job, ' queued'));

  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    job_id BIGINT UNSIGNED NOT NULL,
    status VARCHAR(16)     NOT NULL
  );
  INSERT INTO partman_result VALUES (v_job, 'pending');
  CALL _emit_result(NULL);
END$$

DELIMITER ;
