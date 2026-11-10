DROP FUNCTION IF EXISTS _setting;

DELIMITER $$

-- Value of a part_settings row, or NULL when it does not exist.
CREATE FUNCTION _setting(p_name VARCHAR(64)) RETURNS VARCHAR(255)
  READS SQL DATA
RETURN (SELECT value FROM part_settings WHERE name = p_name)$$

DELIMITER ;
