DROP PROCEDURE IF EXISTS run_maintenance_proc;

DELIMITER $$

-- Same work as run_maintenance(), with the wait between tables and the analyze setting overridable.
--   p_wait     seconds to sleep between tables; NULL = setting maintenance_wait
--   p_analyze  1/0 = override the analyze setting; NULL = use it
CREATE PROCEDURE run_maintenance_proc(IN p_wait DECIMAL(10,3), IN p_analyze TINYINT)
BEGIN
  CALL _run_maintenance(NULL, p_analyze, FALSE, p_wait, NULL);
END$$

DELIMITER ;
