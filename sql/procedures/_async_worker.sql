DROP PROCEDURE IF EXISTS _async_worker;

DELIMITER $$

-- One tick of the async queue (part_async_queue): takes GET_LOCK('partman.async_worker', 0) and returns at once
-- when another worker holds it. Picks the pending job with the fewest runs (then the oldest), or a running one left by a worker that died (the
-- lock is held, so no live worker owns it), marks it running, adds 1 to runs and calls partition_data_proc on the
-- table with the stored options. Taking over a running job adds 1 to resumes; a running job found with resumes at 3
-- (a worker stopped during it 4 times: server restart, killed session) is set failed instead. partition_data_proc keeps part_config.partition_data_in_progress at 1 when a run
-- stops early (batches, max_wait) and sets it to 0 when pmax is empty: 1 leaves the job pending for the next
-- tick, 0 sets it done. An error sets the job failed and stores the error text in message; the error is not
-- raised to the caller, so the next tick goes on with the next job. The one exception: a table busy with a manual
-- partition_data_proc or undo_partition_proc leaves the job pending. A job cancelled
-- meanwhile stays cancelled. One job per tick; the lock is released on every path. partition_data_proc returns
-- no result set, so there is nothing to suppress.
CREATE PROCEDURE _async_worker()
proc: BEGIN
  DECLARE v_job BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_schema, v_table VARCHAR(64);
  DECLARE v_opts JSON;
  DECLARE v_cid INT UNSIGNED;
  DECLARE v_fq VARCHAR(261);
  DECLARE v_left TINYINT;
  DECLARE v_errmsg, v_logmsg TEXT;
  DECLARE v_errno INT;
  DECLARE v_status VARCHAR(16);
  DECLARE v_resumes TINYINT UNSIGNED;
  DECLARE v_locked BOOL DEFAULT FALSE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_errmsg = MESSAGE_TEXT;
    SET v_logmsg = IF(v_errmsg LIKE 'partman: %', v_errmsg, CONCAT('errno ', v_errno, ': ', v_errmsg));
    IF v_job IS NULL THEN
      IF v_locked THEN
        DO RELEASE_LOCK('partman.async_worker');
      END IF;
      RESIGNAL;
    END IF;
    BEGIN
      -- recording the failure must not raise a second error
      DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
      IF v_errmsg LIKE '%another partition_data_proc or undo_partition_proc is running%' THEN
        -- the table is busy with a manual run: not a failure of the job, try again on the next tick
        UPDATE part_async_queue
           SET status = 'pending', message = 'the table is busy with another run; will retry'
         WHERE id = v_job AND status = 'running';
        CALL _log(v_cid, 'partition_data', 'ok', NULL, CONCAT('async job ', v_job, ' waits: the table is busy with another run'));
      ELSE
        UPDATE part_async_queue
           SET status = 'failed', finished_at = NOW(), message = LEFT(v_logmsg, 2000)
         WHERE id = v_job AND status = 'running';
        CALL _log(v_cid, 'partition_data', 'error', NULL, CONCAT('async job ', v_job, ' failed: ', LEFT(v_logmsg, 500)));
      END IF;
    END;
    -- released after the failure is recorded, so no other worker picks the job in between
    IF v_locked THEN
      DO RELEASE_LOCK('partman.async_worker');
    END IF;
  END;

  IF COALESCE(GET_LOCK('partman.async_worker', 0), 0) <> 1 THEN
    LEAVE proc;
  END IF;
  SET v_locked = TRUE;

  SET v_job = (SELECT id FROM part_async_queue WHERE status IN ('pending', 'running') ORDER BY runs, id LIMIT 1);
  IF v_job IS NOT NULL THEN
    SELECT status, resumes, table_schema, table_name INTO v_status, v_resumes, v_schema, v_table
      FROM part_async_queue WHERE id = v_job;
    IF v_status = 'running' AND v_resumes >= 3 THEN
      -- a worker stopped during this job 4 times: do not run it again
      UPDATE part_async_queue
         SET status = 'failed', finished_at = NOW(),
             message = 'a worker stopped during this job 4 times (server restart or killed session); see part_log, then queue it again with partition_data_async'
       WHERE id = v_job AND status = 'running';
      IF ROW_COUNT() > 0 THEN
        -- not cancelled between the pick and the update
        SET v_cid = _config_id(CONCAT(_qi(v_schema), '.', _qi(v_table)));
        CALL _log(v_cid, 'partition_data', 'error', NULL, CONCAT('async job ', v_job, ' failed: a worker stopped during it 4 times'));
      END IF;
      SET v_status = NULL;
      SET v_job = NULL;
    END IF;
  END IF;
  IF v_job IS NOT NULL THEN
    -- resumes first: MySQL and MariaDB assign left to right, so status here is still the old one
    UPDATE part_async_queue
       SET resumes = resumes + IF(status = 'running', 1, 0), status = 'running', started_at = COALESCE(started_at, NOW()), runs = runs + 1, message = NULL
     WHERE id = v_job AND status IN ('pending', 'running');
    IF ROW_COUNT() = 0 THEN
      -- cancelled between the pick and the update
      SET v_job = NULL;
    ELSE
      SELECT table_schema, table_name, options INTO v_schema, v_table, v_opts
        FROM part_async_queue WHERE id = v_job;
      SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table)), v_cid = _config_id(v_fq);
      CALL _log(v_cid, 'partition_data', 'ok', NULL,
                CONCAT('async job ', v_job, ' run started',
                       IF(v_status = 'running', ' (taken over from a worker that stopped during the run)', '')));
      CALL partition_data_proc(v_fq, NULL, v_opts);
      SET v_left = COALESCE((SELECT partition_data_in_progress FROM part_config WHERE id = v_cid), 0);
      IF v_left = 1 THEN
        UPDATE part_async_queue
           SET status = 'pending', message = 'run stopped early; rows may remain in pmax'
         WHERE id = v_job AND status = 'running';
      ELSE
        UPDATE part_async_queue
           SET status = 'done', finished_at = NOW(), message = 'pmax is empty'
         WHERE id = v_job AND status = 'running';
      END IF;
      -- the updates above leave a job cancelled during the run as it is; the log says what the row says
      SET v_status = (SELECT status FROM part_async_queue WHERE id = v_job);
      CALL _log(v_cid, 'partition_data', 'ok', NULL,
                CONCAT('async job ', v_job,
                       CASE v_status WHEN 'pending' THEN ' run stopped early, pending'
                                     WHEN 'done' THEN ' done'
                                     ELSE CONCAT(' run ended; the job is ', COALESCE(v_status, 'gone')) END));
    END IF;
  END IF;

  DO RELEASE_LOCK('partman.async_worker');
  SET v_locked = FALSE;
END$$

DELIMITER ;
