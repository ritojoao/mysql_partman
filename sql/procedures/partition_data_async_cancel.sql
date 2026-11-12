DROP PROCEDURE IF EXISTS partition_data_async_cancel;

DELIMITER $$

-- Cancel an async job (see partition_data_async). A pending job is cancelled at once. A running job is marked
-- cancelled too: the worker is inside partition_data_proc, which finishes the run it is in (bound it with the
-- job options batches or max_wait) and then leaves the job cancelled. Rows already moved stay moved; a stopped drain
-- keeps its position, so partition_data_proc on the table resumes it. A finished or unknown job is an error.
--   p_job_id  part_async_queue.id, as returned by partition_data_async
CREATE PROCEDURE partition_data_async_cancel(IN p_job_id BIGINT UNSIGNED)
BEGIN
  DECLARE v_status VARCHAR(16);
  DECLARE v_schema, v_table VARCHAR(64);
  DECLARE v_cid INT UNSIGNED;

  SELECT status, table_schema, table_name INTO v_status, v_schema, v_table
    FROM part_async_queue WHERE id = p_job_id;
  IF v_status IS NULL THEN
    CALL _fail(CONCAT('no such async job: ', COALESCE(p_job_id, 'NULL')));
  END IF;
  IF v_status NOT IN ('pending', 'running') THEN
    CALL _fail(CONCAT('async job ', p_job_id, ' is already ', v_status));
  END IF;
  UPDATE part_async_queue
     SET status = 'cancelled', finished_at = NOW(), message = 'cancelled'
   WHERE id = p_job_id AND status IN ('pending', 'running');
  IF ROW_COUNT() = 0 THEN
    CALL _fail(CONCAT('async job ', p_job_id, ' has just finished'));
  END IF;
  SET v_cid = _config_id(CONCAT(_qi(v_schema), '.', _qi(v_table)));
  -- a table that left part_config has no id: the message then carries the table
  CALL _log(v_cid, 'partition_data', 'ok', NULL,
            CONCAT('async job ', p_job_id, ' cancelled (was ', v_status, ')',
                   IF(v_cid IS NULL, CONCAT(' for ', _qi(v_schema), '.', _qi(v_table), ', no longer managed'), '')));
END$$

DELIMITER ;
