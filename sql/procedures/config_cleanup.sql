DROP PROCEDURE IF EXISTS config_cleanup;

DELIMITER $$

-- Stop managing a table: delete its part_config row. The table, its partitions and its data are not
-- touched, and part_log rows stay. Logged (action config_cleanup) before the row goes.
-- Raises an error when the table is not managed.
-- Holds GET_LOCK('partman.maintenance') like the scheduled run does (waiting up to the table's lock_wait_timeout,
-- then raising an error), so the row never goes while a maintenance run works on the table.
CREATE PROCEDURE config_cleanup(IN p_table VARCHAR(261))
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_lwt INT UNSIGNED;
  DECLARE v_locked BOOL DEFAULT FALSE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF v_locked THEN
      DO RELEASE_LOCK('partman.maintenance');
    END IF;
    RESIGNAL;
  END;

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  SET @partman_run_id = NULL;
  SELECT LEAST(GREATEST(lock_wait_timeout, 1), 3600) INTO v_lwt FROM part_config WHERE id = v_id;
  IF COALESCE(GET_LOCK('partman.maintenance', v_lwt), 0) <> 1 THEN
    CALL _fail('a maintenance run or another manual call holds the lock partman.maintenance; try again later');
  END IF;
  SET v_locked = TRUE;
  CALL _log(v_id, 'config_cleanup', 'ok', NULL, 'removed from part_config; table and partitions untouched');
  DELETE FROM part_config WHERE id = v_id;
  DO RELEASE_LOCK('partman.maintenance');
  SET v_locked = FALSE;
END$$

DELIMITER ;
