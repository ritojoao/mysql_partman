DROP PROCEDURE IF EXISTS run_maintenance_table;

DELIMITER $$

-- Maintain one table ('schema.table'), or every table with automatic_maintenance = 1 when p_table is NULL.
--   p_analyze  1/0 = override the analyze setting; NULL = use it (analyze_new_partition, then setting analyze)
--   p_dry_run  1 = change nothing; the statements are written to part_log with status dry_run and
--              returned as a result set (action, statement, message)
-- Any p_analyze or p_dry_run other than 0, 1 or NULL is refused before anything runs.
CREATE PROCEDURE run_maintenance_table(IN p_table VARCHAR(261), IN p_analyze TINYINT, IN p_dry_run TINYINT)
BEGIN
  IF p_analyze IS NOT NULL AND p_analyze NOT IN (0, 1) THEN
    CALL _fail('analyze must be 0, 1 or NULL');
  END IF;
  IF p_dry_run IS NOT NULL AND p_dry_run NOT IN (0, 1) THEN
    CALL _fail('dry_run must be 0, 1 or NULL');
  END IF;
  CALL _run_maintenance(p_table, p_analyze, p_dry_run, 0, NULL);
END$$

DELIMITER ;
