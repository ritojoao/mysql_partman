DROP PROCEDURE IF EXISTS _move_columns;

DELIMITER $$

-- The column list for moving rows from an origin table into a destination table: the destination's
-- columns without generated ones (DEFAULT_GENERATED columns are writable and stay), quoted, in table order. Raises an error when a column exists on only one
-- side (rows would be lost or the insert would fail): the two tables must have the same columns.
-- p_ignored (comma list of column names, or NULL): these columns are left out of both checks and of the list, so the
-- destination column takes its default. A name that exists in neither table, the control column and a primary key
-- column of either table are refused. NULL changes nothing.
CREATE PROCEDURE _move_columns(IN p_o_schema VARCHAR(64), IN p_o_table VARCHAR(64),
                               IN p_d_schema VARCHAR(64), IN p_d_table VARCHAR(64), IN p_ignored TEXT, OUT p_cols TEXT)
BEGIN
  DECLARE v_missing VARCHAR(64);
  DECLARE v_ign TEXT DEFAULT COALESCE(p_ignored, '');
  DECLARE v_name VARCHAR(64);
  DECLARE v_ctl VARCHAR(64);
  DECLARE v_i, v_n INT DEFAULT 0;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;

  IF v_ign <> '' THEN
    SET v_n = CHAR_LENGTH(v_ign) - CHAR_LENGTH(REPLACE(v_ign, ',', '')) + 1;
    SET v_ctl = (SELECT MIN(control_column) FROM part_config
                  WHERE (table_schema = p_o_schema AND table_name = p_o_table)
                     OR (table_schema = p_d_schema AND table_name = p_d_table));
    WHILE v_i < v_n DO
      SET v_i = v_i + 1, v_name = SUBSTRING_INDEX(SUBSTRING_INDEX(v_ign, ',', v_i), ',', -1);
      IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS AS c
                      WHERE c.COLUMN_NAME = v_name
                        AND ((c.TABLE_SCHEMA = p_o_schema AND c.TABLE_NAME = p_o_table)
                          OR (c.TABLE_SCHEMA = p_d_schema AND c.TABLE_NAME = p_d_table))) THEN
        CALL _fail(CONCAT('ignored column ', v_name, ' exists in neither ', p_o_table, ' nor ', p_d_table));
      END IF;
      IF v_ctl IS NOT NULL AND v_name = v_ctl THEN
        CALL _fail(CONCAT('ignored column ', v_name, ' is the control column'));
      END IF;
      IF EXISTS (SELECT 1 FROM information_schema.COLUMNS AS c
                  WHERE c.COLUMN_NAME = v_name AND c.COLUMN_KEY = 'PRI'
                    AND ((c.TABLE_SCHEMA = p_o_schema AND c.TABLE_NAME = p_o_table)
                      OR (c.TABLE_SCHEMA = p_d_schema AND c.TABLE_NAME = p_d_table))) THEN
        CALL _fail(CONCAT('ignored column ', v_name, ' is part of the primary key'));
      END IF;
    END WHILE;
  END IF;

  SET v_missing = (SELECT MIN(d.COLUMN_NAME)
                     FROM information_schema.COLUMNS AS d
                    WHERE d.TABLE_SCHEMA = p_d_schema AND d.TABLE_NAME = p_d_table AND d.EXTRA NOT LIKE '%VIRTUAL GENERATED%' AND d.EXTRA NOT LIKE '%STORED GENERATED%'
                      AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS AS o
                                       WHERE o.TABLE_SCHEMA = p_o_schema AND o.TABLE_NAME = p_o_table
                                         AND o.COLUMN_NAME = d.COLUMN_NAME)
                      AND FIND_IN_SET(d.COLUMN_NAME, v_ign) = 0);
  IF v_missing IS NOT NULL THEN
    CALL _fail(CONCAT('column ', v_missing, ' of ', p_d_table, ' is missing in ', p_o_table, '; same columns needed'));
  END IF;
  SET v_missing = (SELECT MIN(o.COLUMN_NAME)
                     FROM information_schema.COLUMNS AS o
                    WHERE o.TABLE_SCHEMA = p_o_schema AND o.TABLE_NAME = p_o_table AND o.EXTRA NOT LIKE '%VIRTUAL GENERATED%' AND o.EXTRA NOT LIKE '%STORED GENERATED%'
                      AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS AS d
                                       WHERE d.TABLE_SCHEMA = p_d_schema AND d.TABLE_NAME = p_d_table
                                         AND d.COLUMN_NAME = o.COLUMN_NAME)
                      AND FIND_IN_SET(o.COLUMN_NAME, v_ign) = 0);
  IF v_missing IS NOT NULL THEN
    CALL _fail(CONCAT('column ', v_missing, ' of ', p_o_table, ' is missing in ', p_d_table, '; same columns needed'));
  END IF;
  SET SESSION group_concat_max_len = 1048576;
  SET p_cols = (SELECT GROUP_CONCAT(_qi(d.COLUMN_NAME) ORDER BY d.ORDINAL_POSITION SEPARATOR ', ')
                  FROM information_schema.COLUMNS AS d
                 WHERE d.TABLE_SCHEMA = p_d_schema AND d.TABLE_NAME = p_d_table AND d.EXTRA NOT LIKE '%VIRTUAL GENERATED%' AND d.EXTRA NOT LIKE '%STORED GENERATED%'
                   AND FIND_IN_SET(d.COLUMN_NAME, v_ign) = 0);
  SET SESSION group_concat_max_len = v_old_gcml;
END$$

DELIMITER ;
