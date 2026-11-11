DROP PROCEDURE IF EXISTS create_partition_id;

DELIMITER $$

-- Create every partition of an id table from the last bound up to the one that holds p_until, by
-- splitting pmax (ADD PARTITION when the table has no pmax; LIST layouts add one partition per id).
-- Rules and errors as in create_partition_time.
CREATE PROCEDURE create_partition_id(IN p_table VARCHAR(261), IN p_until BIGINT)
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  CALL _create_until(v_id, 'id', NULL, p_until, FALSE);
END$$

DELIMITER ;
