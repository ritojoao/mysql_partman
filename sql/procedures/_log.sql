DROP PROCEDURE IF EXISTS _log;

DELIMITER $$

CREATE PROCEDURE _log(IN p_id INT UNSIGNED, IN p_action VARCHAR(32), IN p_status VARCHAR(16),
                      IN p_stmt LONGTEXT, IN p_msg TEXT)
BEGIN
  -- @partman_run_id is set by _run_maintenance for the length of one call, NULL otherwise.
  -- while a table's time zone is in force (_tz_enter) the time is written in the caller's zone
  INSERT INTO part_log (logged_at, config_id, table_schema, table_name, action, status, statement, message, run_id)
  SELECT IF(@partman_orig_tz IS NULL, NOW(3), COALESCE(CONVERT_TZ(NOW(3), @@SESSION.time_zone, @partman_orig_tz), NOW(3))),
         p_id, c.table_schema, c.table_name, p_action, p_status,
         IF(CHAR_LENGTH(p_stmt) > 16000, CONCAT(LEFT(p_stmt, 16000), ' ...'), p_stmt), p_msg, @partman_run_id
    FROM (SELECT 1) AS one
    LEFT JOIN part_config AS c ON c.id = p_id;
END$$

DELIMITER ;
