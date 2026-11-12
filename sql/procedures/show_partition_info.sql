DROP PROCEDURE IF EXISTS show_partition_info;

DELIMITER $$

-- The row show_partitions returns for one partition (same columns, also in partman.partman_result).
-- Raises 'partman: partition not found: <name>' when the table has no partition of that name.
CREATE PROCEDURE show_partition_info(IN p_table VARCHAR(261), IN p_partition VARCHAR(64))
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    CALL _tz_leave(v_old_tz);
    RESIGNAL;
  END;

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  CALL _tz_enter(v_id);
  CALL _bounds(v_id, 1);
  CALL _tz_leave(v_old_tz);
  IF p_partition IS NULL OR NOT EXISTS (SELECT 1 FROM _partition_bounds WHERE name = p_partition) THEN
    CALL _fail(CONCAT('partition not found: ', COALESCE(p_partition, 'NULL')));
  END IF;
  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    `position`     INT NOT NULL,
    partition_name VARCHAR(64) NOT NULL,
    lower_bound    VARCHAR(40) NULL,
    upper_bound    VARCHAR(40) NULL,
    table_rows     BIGINT UNSIGNED NULL,
    data_bytes     BIGINT UNSIGNED NULL,
    index_bytes    BIGINT UNSIGNED NULL,
    is_current     TINYINT NOT NULL,
    is_pmax        TINYINT NOT NULL
  );
  INSERT INTO partman_result
  SELECT pos, name, lower_text, upper_text, table_rows, data_bytes, index_bytes, is_current, is_pmax
    FROM _partition_bounds WHERE name = p_partition;
  CALL _emit_result(NULL);
END$$

DELIMITER ;
