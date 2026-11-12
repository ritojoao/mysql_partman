DROP PROCEDURE IF EXISTS run_analyze;

DELIMITER $$

-- ANALYZE TABLE on the whole managed table; NULL = every managed table (by schema and name).
-- Each statement is logged (action analyze) through _exec, with the table's lock_wait_timeout and retries.
-- ANALYZE returns its own result set (Table, Op, Msg_type, Msg_text), one per table, to the caller.
-- One table: raises an error when the statement fails or the table does not exist. All tables: a
-- failure is logged (status error) and the next table runs.
CREATE PROCEDURE run_analyze(IN p_table VARCHAR(261))
BEGIN
  DECLARE v_done BOOL DEFAULT FALSE;
  DECLARE v_id, v_one INT UNSIGNED;
  DECLARE v_schema, v_table VARCHAR(64);
  DECLARE v_lwt INT UNSIGNED;
  DECLARE v_ok BOOL;
  DECLARE v_msg TEXT;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE cur CURSOR FOR
    SELECT id, table_schema, table_name, lock_wait_timeout FROM part_config
     WHERE p_table IS NULL OR id = v_one
     ORDER BY table_schema, table_name;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;
  -- a statement that fails (a part_log insert refused, a killed sleep) must not leave the table's lock_wait_timeout
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET SESSION lock_wait_timeout = v_old_lwt;
    RESIGNAL;
  END;

  SET v_one = _config_id(p_table);
  IF p_table IS NOT NULL AND v_one IS NULL THEN
    CALL _fail(CONCAT('not managed: ', p_table));
  END IF;
  SET @partman_run_id = NULL;

  OPEN cur;
  tables: LOOP
    FETCH cur INTO v_id, v_schema, v_table, v_lwt;
    IF v_done THEN
      LEAVE tables;
    END IF;
    -- ANALYZE TABLE reports a missing table in its own result set, not as an error: look first
    IF EXISTS (SELECT 1 FROM information_schema.TABLES WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table) THEN
      SET v_lwt = LEAST(GREATEST(v_lwt, 1), 3600);
      SET SESSION lock_wait_timeout = v_lwt;
      CALL _exec(v_id, 'analyze', CONCAT('ANALYZE TABLE ', _qi(v_schema), '.', _qi(v_table)), FALSE, v_ok, v_msg);
      SET SESSION lock_wait_timeout = v_old_lwt;
    ELSE
      SET v_ok = FALSE, v_msg = CONCAT('table does not exist: ', v_schema, '.', v_table);
      CALL _log(v_id, 'analyze', 'error', NULL, v_msg);
    END IF;
    IF NOT v_ok AND p_table IS NOT NULL THEN
      CLOSE cur;
      CALL _fail(v_msg);
    END IF;
  END LOOP;
  CLOSE cur;
END$$

DELIMITER ;
