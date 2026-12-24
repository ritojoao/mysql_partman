DROP PROCEDURE IF EXISTS _convert_maxkey;

DELIMITER $$

-- The highest value of column p_key, as a SQL literal to put in a condition: X'..' for binary types (their bytes
-- are not text: CAST AS CHAR may give NULL), the quoted text otherwise. NULL when there is no row; a NULL maximum
-- over existing rows is an error. p_schema.p_table says the type of the column; p_from is the FROM clause to read,
-- NULL = that table.
CREATE PROCEDURE _convert_maxkey(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), IN p_key VARCHAR(64), IN p_from TEXT,
                                 OUT p_lit TEXT)
BEGIN
  DECLARE v_type VARCHAR(64);
  DECLARE v_from TEXT DEFAULT COALESCE(p_from, CONCAT(_qi(p_schema), '.', _qi(p_table)));
  DECLARE v_max TEXT DEFAULT CONCAT('MAX(', _qi(p_key), ')');

  SELECT DATA_TYPE INTO v_type FROM information_schema.COLUMNS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table AND COLUMN_NAME = p_key;
  SET @partman_cv_mk = NULL;
  SET @partman_cv_sql = CONCAT('SELECT ', IF(v_type IN ('binary', 'varbinary', 'tinyblob', 'blob', 'mediumblob', 'longblob'),
    CONCAT('IF(', v_max, ' IS NULL, NULL, CONCAT(''X'''''', HEX(', v_max, '), ''''''''))'),
    CONCAT('IF(CAST(', v_max, ' AS CHAR) IS NULL, NULL, QUOTE(CAST(', v_max, ' AS CHAR)))')),
    ' INTO @partman_cv_mk FROM ', v_from);
  PREPARE partman_cv FROM @partman_cv_sql;
  EXECUTE partman_cv;
  DEALLOCATE PREPARE partman_cv;
  SET p_lit = @partman_cv_mk;
  IF p_lit IS NULL THEN
    SET @partman_cv_sql = CONCAT('SELECT EXISTS (SELECT 1 FROM ', v_from, ') INTO @partman_cv_mk');
    PREPARE partman_cv FROM @partman_cv_sql;
    EXECUTE partman_cv;
    DEALLOCATE PREPARE partman_cv;
    IF @partman_cv_mk THEN
      CALL _fail(CONCAT('cannot read the highest value of column ', LEFT(p_key, 30), ' of ', LEFT(p_schema, 20), '.', LEFT(p_table, 20)));
    END IF;
  END IF;
  SET @partman_cv_sql = NULL, @partman_cv_mk = NULL;
END$$

DELIMITER ;
