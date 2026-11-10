DROP PROCEDURE IF EXISTS _run_maintenance;

DELIMITER $$

-- The engine behind run_maintenance, run_maintenance_table and run_maintenance_proc.
--   p_table    'schema.table' (ignores automatic_maintenance), or NULL = every table with automatic_maintenance = 1
--   p_analyze  1/0 or NULL = follow the setting
--   p_wait     seconds to sleep between tables; NULL = setting maintenance_wait
-- Tables run ordered by maintenance_order (NULL last), then schema and name. Every part_log row of a call
-- carries one run_id. A dry run returns the plan as a result set (action, statement, message).
-- Returns at once, logging one 'skipped' row, while the server is read only and setting skip_read_only is on.
-- A run over every table ends by purging part_log rows older than setting log_retention_days.
CREATE PROCEDURE _run_maintenance(IN p_table VARCHAR(130), IN p_analyze TINYINT, IN p_dry_run BOOL,
                                  IN p_wait DECIMAL(10,3))
proc: BEGIN
  DECLARE v_done BOOL DEFAULT FALSE;
  DECLARE v_first BOOL DEFAULT TRUE;
  DECLARE v_id INT UNSIGNED;
  DECLARE v_run BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_dry BOOL DEFAULT COALESCE(p_dry_run, FALSE);
  DECLARE v_wait DECIMAL(10,3) DEFAULT GREATEST(COALESCE(p_wait, CAST(_setting('maintenance_wait') AS DECIMAL(10,3)), 0), 0);
  DECLARE v_days BIGINT UNSIGNED DEFAULT 0;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;
  DECLARE cur CURSOR FOR
    SELECT id FROM part_config
     WHERE (p_table IS NULL AND automatic_maintenance = 1)
        OR CONCAT(table_schema, '.', table_name) = REPLACE(p_table, '`', '')
     ORDER BY maintenance_order IS NULL, maintenance_order, table_schema, table_name;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;

  IF p_table IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM part_config WHERE CONCAT(table_schema, '.', table_name) = REPLACE(p_table, '`', '')) THEN
    CALL _fail(CONCAT('not managed: ', p_table));
  END IF;

  SET @partman_run_id = NULL;
  IF COALESCE(_setting('skip_read_only'), 'on') = 'on' AND (@@GLOBAL.read_only = 1 OR @@GLOBAL.super_read_only = 1) THEN
    BEGIN
      -- super_read_only refuses even this INSERT; then there is nothing to do but return
      DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
      CALL _log(NULL, 'maintenance', 'skipped', NULL, 'server is read only (setting skip_read_only is on); nothing done');
    END;
    IF v_dry THEN
      SELECT action, statement, message FROM part_log WHERE FALSE;
    END IF;
    LEAVE proc;
  END IF;

  IF GET_LOCK('partman.maintenance', 0) <> 1 THEN
    CALL _log(NULL, 'maintenance', 'skip', NULL, 'another maintenance run holds the lock');
  ELSE
    -- Under the lock, so two runs never share an id.
    SET v_run = (SELECT COALESCE(MAX(run_id), 0) + 1 FROM part_log);
    SET @partman_run_id = v_run;

    OPEN cur;
    tables: LOOP
      FETCH cur INTO v_id;
      IF v_done THEN
        LEAVE tables;
      END IF;
      IF NOT v_first AND v_wait > 0 THEN
        DO SLEEP(v_wait);
      END IF;
      SET v_first = FALSE;
      BEGIN
        -- One broken table must not stop the others.
        DECLARE EXIT HANDLER FOR SQLEXCEPTION
        BEGIN
          GET DIAGNOSTICS CONDITION 1 @partman_errno = MYSQL_ERRNO, @partman_msg = MESSAGE_TEXT;
          CALL _log(v_id, 'maintenance', 'error', NULL, CONCAT('errno ', @partman_errno, ': ', @partman_msg));
          IF NOT v_dry THEN
            UPDATE part_config SET maintenance_last_run = NULL WHERE id = v_id;
          END IF;
        END;
        CALL _maintain_one(v_id, p_analyze, v_dry);
      END;
    END LOOP;
    CLOSE cur;

    SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;

    IF p_table IS NULL AND NOT v_dry THEN
      BEGIN
        -- a failed purge must not fail the run
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
        SET v_days = COALESCE(CAST(_setting('log_retention_days') AS UNSIGNED), 0);
        IF v_days > 0 THEN
          DELETE FROM part_log WHERE logged_at < NOW(3) - INTERVAL v_days DAY ORDER BY logged_at LIMIT 10000;
        END IF;
      END;
    END IF;
    DO RELEASE_LOCK('partman.maintenance');
    SET @partman_run_id = NULL;
  END IF;

  IF v_dry THEN
    SELECT action, statement, message
      FROM part_log
     WHERE v_run IS NOT NULL AND run_id = v_run AND status = 'dry_run'
     ORDER BY id;
  END IF;
END$$

DELIMITER ;
