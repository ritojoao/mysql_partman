DROP PROCEDURE IF EXISTS _move_columns;

DELIMITER $$

-- The column list for moving rows from an origin table into a destination table: the destination's
-- columns without generated ones (DEFAULT_GENERATED columns are writable and stay), quoted, in table order. Raises an error when a column exists on only one
-- side (rows would be lost or the insert would fail): the two tables must have the same columns.
CREATE PROCEDURE _move_columns(IN p_o_schema VARCHAR(64), IN p_o_table VARCHAR(64),
                               IN p_d_schema VARCHAR(64), IN p_d_table VARCHAR(64), OUT p_cols TEXT)
BEGIN
  DECLARE v_missing VARCHAR(64);
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;

  SET v_missing = (SELECT MIN(d.COLUMN_NAME)
                     FROM information_schema.COLUMNS AS d
                    WHERE d.TABLE_SCHEMA = p_d_schema AND d.TABLE_NAME = p_d_table AND d.EXTRA NOT LIKE '%VIRTUAL GENERATED%' AND d.EXTRA NOT LIKE '%STORED GENERATED%'
                      AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS AS o
                                       WHERE o.TABLE_SCHEMA = p_o_schema AND o.TABLE_NAME = p_o_table
                                         AND o.COLUMN_NAME = d.COLUMN_NAME));
  IF v_missing IS NOT NULL THEN
    CALL _fail(CONCAT('column ', v_missing, ' of ', p_d_table, ' is missing in ', p_o_table, '; same columns needed'));
  END IF;
  SET v_missing = (SELECT MIN(o.COLUMN_NAME)
                     FROM information_schema.COLUMNS AS o
                    WHERE o.TABLE_SCHEMA = p_o_schema AND o.TABLE_NAME = p_o_table AND o.EXTRA NOT LIKE '%VIRTUAL GENERATED%' AND o.EXTRA NOT LIKE '%STORED GENERATED%'
                      AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS AS d
                                       WHERE d.TABLE_SCHEMA = p_d_schema AND d.TABLE_NAME = p_d_table
                                         AND d.COLUMN_NAME = o.COLUMN_NAME));
  IF v_missing IS NOT NULL THEN
    CALL _fail(CONCAT('column ', v_missing, ' of ', p_o_table, ' is missing in ', p_d_table, '; same columns needed'));
  END IF;
  SET SESSION group_concat_max_len = 1048576;
  SET p_cols = (SELECT GROUP_CONCAT(_qi(d.COLUMN_NAME) ORDER BY d.ORDINAL_POSITION SEPARATOR ', ')
                  FROM information_schema.COLUMNS AS d
                 WHERE d.TABLE_SCHEMA = p_d_schema AND d.TABLE_NAME = p_d_table AND d.EXTRA NOT LIKE '%VIRTUAL GENERATED%' AND d.EXTRA NOT LIKE '%STORED GENERATED%');
  SET SESSION group_concat_max_len = v_old_gcml;
END$$

DELIMITER ;
