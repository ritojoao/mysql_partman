DROP PROCEDURE IF EXISTS run_maintenance;

DELIMITER $$

-- Maintain every table with automatic_maintenance = 1, sleeping setting maintenance_wait seconds between tables.
CREATE PROCEDURE run_maintenance()
BEGIN
  CALL _run_maintenance(NULL, NULL, FALSE, NULL, NULL);
END$$

DELIMITER ;
