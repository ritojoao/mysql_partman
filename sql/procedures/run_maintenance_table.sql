DROP PROCEDURE IF EXISTS run_maintenance_table;

DELIMITER $$

-- Maintain one table ('schema.table'), or every table with automatic_maintenance = 1 when p_table is NULL.
--   p_analyze  1/0 = override the analyze setting; NULL = use it (analyze_new_partition, then setting analyze)
--   p_dry_run  1 = change nothing; the statements are written to part_log with status dry_run and
--              returned as a result set (action, statement, message)
CREATE PROCEDURE run_maintenance_table(IN p_table VARCHAR(261), IN p_analyze TINYINT, IN p_dry_run BOOL)
BEGIN
  CALL _run_maintenance(p_table, p_analyze, p_dry_run, 0, NULL);
END$$

DELIMITER ;
