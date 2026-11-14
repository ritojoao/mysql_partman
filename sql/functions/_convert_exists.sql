DROP FUNCTION IF EXISTS _convert_exists;

DELIMITER $$

-- 1 when schema.table exists (table or view), 0 when not.
CREATE FUNCTION _convert_exists(p_schema VARCHAR(64), p_table VARCHAR(64)) RETURNS TINYINT
  READS SQL DATA
BEGIN
  RETURN EXISTS (SELECT 1 FROM information_schema.TABLES WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table);
END$$

DELIMITER ;
