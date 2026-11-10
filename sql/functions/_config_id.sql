DROP FUNCTION IF EXISTS _config_id;

DELIMITER $$

-- part_config.id of 'schema.table' (backticks allowed), or NULL when the table is not managed.
CREATE FUNCTION _config_id(p_table VARCHAR(130)) RETURNS INT UNSIGNED
  READS SQL DATA
RETURN (SELECT id FROM part_config
         WHERE CONCAT(table_schema, '.', table_name) = REPLACE(p_table, '`', ''))$$

DELIMITER ;
