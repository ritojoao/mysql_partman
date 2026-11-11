DROP PROCEDURE IF EXISTS run_maintenance_schema;

DELIMITER $$

-- Same work as run_maintenance(), limited to the tables with automatic_maintenance = 1 of one schema (the unit a
-- per-schema event runs; see maintenance_event_definition). A schema without managed tables is not an error:
-- nothing runs, the log and the lock behave as for a run with no tables. NULL raises an error.
--   p_schema   the table_schema of the managed tables, exactly as stored in part_config
CREATE PROCEDURE run_maintenance_schema(IN p_schema VARCHAR(64))
BEGIN
  IF p_schema IS NULL THEN
    CALL _fail('schema must not be NULL');
  END IF;
  CALL _run_maintenance(NULL, NULL, FALSE, NULL, p_schema);
END$$

DELIMITER ;
