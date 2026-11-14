DROP FUNCTION IF EXISTS _convert_partitioned;

DELIMITER $$

-- 1 when schema.table is a partitioned table, 0 when it is a plain table or does not exist.
CREATE FUNCTION _convert_partitioned(p_schema VARCHAR(64), p_table VARCHAR(64)) RETURNS TINYINT
  READS SQL DATA
BEGIN
  RETURN EXISTS (SELECT 1 FROM information_schema.PARTITIONS
                  WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table AND PARTITION_NAME IS NOT NULL);
END$$

DELIMITER ;
