DROP PROCEDURE IF EXISTS _export_source;

DELIMITER $$

-- Where an export reads a partition from: the archive table when it exists, else the live partition.
--   p_src        quoted FROM clause (table, or table PARTITION (p))
--   p_is_archive 1 = archive table, 0 = live partition
-- Raises an error when neither exists.
CREATE PROCEDURE _export_source(IN p_id INT UNSIGNED, IN p_partition VARCHAR(64), OUT p_aschema VARCHAR(64),
                                OUT p_archive VARCHAR(64), OUT p_src TEXT, OUT p_is_archive BOOL)
BEGIN
  DECLARE v_schema, v_table, v_rschema VARCHAR(64);

  SELECT table_schema, table_name, retention_schema INTO v_schema, v_table, v_rschema
    FROM part_config WHERE id = p_id;
  SET p_aschema = COALESCE(NULLIF(v_rschema, ''), v_schema),
      p_archive = _archive_name(v_schema, v_table, p_partition);
  IF EXISTS (SELECT 1 FROM information_schema.TABLES
              WHERE TABLE_SCHEMA = p_aschema AND TABLE_NAME = p_archive AND TABLE_TYPE = 'BASE TABLE') THEN
    SET p_src = CONCAT(_qi(p_aschema), '.', _qi(p_archive)), p_is_archive = TRUE;
  ELSEIF EXISTS (SELECT 1 FROM information_schema.PARTITIONS
                  WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME = p_partition) THEN
    SET p_src = CONCAT(_qi(v_schema), '.', _qi(v_table), ' PARTITION (', _qi(p_partition), ')'),
        p_is_archive = FALSE, p_aschema = NULL, p_archive = NULL;
  ELSE
    CALL _fail(CONCAT('no archive table and no partition named ', COALESCE(p_partition, 'NULL')));
  END IF;
END$$

DELIMITER ;
