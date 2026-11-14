DROP PROCEDURE IF EXISTS _convert_maxkey;

DELIMITER $$

-- The highest value of column p_key in schema.table, as text; NULL when the table is empty.
CREATE PROCEDURE _convert_maxkey(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), IN p_key VARCHAR(64), OUT p_max TEXT)
BEGIN
  SET @partman_cv_mk = NULL;
  SET @partman_cv_sql = CONCAT('SELECT CAST(MAX(', _qi(p_key), ') AS CHAR) INTO @partman_cv_mk FROM ', _qi(p_schema), '.', _qi(p_table));
  PREPARE partman_cv FROM @partman_cv_sql;
  EXECUTE partman_cv;
  DEALLOCATE PREPARE partman_cv;
  SET p_max = @partman_cv_mk, @partman_cv_sql = NULL, @partman_cv_mk = NULL;
END$$

DELIMITER ;
