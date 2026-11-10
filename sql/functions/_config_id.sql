DROP FUNCTION IF EXISTS _config_id;

DELIMITER $$

-- part_config.id of a table name, quoted or unquoted (see _split_name): dots and doubled backticks are allowed
-- inside quoted names. NULL when the name does not parse or the table is not managed.
CREATE FUNCTION _config_id(p_table VARCHAR(261)) RETURNS INT UNSIGNED
  READS SQL DATA
BEGIN
  DECLARE v_schema VARCHAR(64);
  DECLARE v_name VARCHAR(64);
  CALL _split_name(p_table, v_schema, v_name);
  RETURN (SELECT id FROM part_config WHERE table_schema = v_schema AND table_name = v_name);
END$$

DELIMITER ;
