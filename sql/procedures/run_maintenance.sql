DROP PROCEDURE IF EXISTS run_maintenance;

DELIMITER $$

CREATE PROCEDURE run_maintenance()
BEGIN
  CALL run_maintenance_table(NULL, FALSE);
END$$

DELIMITER ;
