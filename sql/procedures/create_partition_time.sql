DROP PROCEDURE IF EXISTS create_partition_time;

DELIMITER $$

-- Create every partition of a time table from the last bound up to the one that holds p_until, by
-- splitting pmax (or appending with ADD PARTITION when the table has no pmax), for example before a backfill.
-- Same rules as maintenance: pmax must be empty or hold at most pmax_repair_max_rows rows, and no more than
-- max_partitions_per_run partitions are created; beyond that it raises an error and creates nothing.
-- Does nothing when the partition exists. Logged as create_partition.
-- More than 400 partitions take several statements: when a later one fails, the earlier partitions stay and the
-- error says how many; calling again continues. Refused while a long transaction holds the table (see _create_until).
CREATE PROCEDURE create_partition_time(IN p_table VARCHAR(261), IN p_until DATETIME)
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  CALL _create_until(v_id, 'time', p_until, NULL, FALSE);
END$$

DELIMITER ;
