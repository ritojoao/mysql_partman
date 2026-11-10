DROP PROCEDURE IF EXISTS run_maintenance_table;

DELIMITER $$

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

DELIMITER ;
