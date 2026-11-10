DROP PROCEDURE IF EXISTS config_cleanup;

DELIMITER $$

-- Stop managing a table: delete its part_config row. The table, its partitions and its data are not
-- touched, and part_log rows stay. Logged (action config_cleanup) before the row goes.
-- Raises an error when the table is not managed.
CREATE PROCEDURE config_cleanup(IN p_table VARCHAR(261))
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  SET @partman_run_id = NULL;
  CALL _log(v_id, 'config_cleanup', 'ok', NULL, 'removed from part_config; table and partitions untouched');
  DELETE FROM part_config WHERE id = v_id;
END$$

DELIMITER ;
