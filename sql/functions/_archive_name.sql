DROP FUNCTION IF EXISTS _archive_name;

DELIMITER $$

-- Name of the archive table of a partition, as _retention_apply builds it: <table>_<partition>; when longer than 64:
-- <table prefix>_<8 hex of SHA2(schema.table, 256)>_<partition>.
CREATE FUNCTION _archive_name(p_schema VARCHAR(64), p_table VARCHAR(64), p_part VARCHAR(64)) RETURNS VARCHAR(64)
  DETERMINISTIC NO SQL
BEGIN
  IF CHAR_LENGTH(CONCAT(p_table, '_', p_part)) > 64 THEN
    RETURN LEFT(CONCAT(LEFT(p_table, GREATEST(64 - CHAR_LENGTH(p_part) - 10, 0)), '_',
                       LEFT(SHA2(CONCAT(p_schema, '.', p_table), 256), 8), '_', p_part), 64);
  END IF;
  RETURN CONCAT(p_table, '_', p_part);
END$$

DELIMITER ;
