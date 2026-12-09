DROP FUNCTION IF EXISTS _convert_column_diff;

DELIMITER $$

-- Number of columns of schema.table 1 with no column of the same name, position and type in table 2, plus the same
-- the other way round: 0 means the two tables have the same columns (what INSERT ... SELECT * between them needs).
CREATE FUNCTION _convert_column_diff(p_s1 VARCHAR(64), p_t1 VARCHAR(64), p_s2 VARCHAR(64), p_t2 VARCHAR(64)) RETURNS INT
  READS SQL DATA
BEGIN
  RETURN (SELECT COUNT(*) FROM information_schema.COLUMNS a
           WHERE a.TABLE_SCHEMA = p_s1 AND a.TABLE_NAME = p_t1
             AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS b
                              WHERE b.TABLE_SCHEMA = p_s2 AND b.TABLE_NAME = p_t2 AND b.COLUMN_NAME = a.COLUMN_NAME
                                AND b.ORDINAL_POSITION = a.ORDINAL_POSITION AND b.COLUMN_TYPE = a.COLUMN_TYPE))
       + (SELECT COUNT(*) FROM information_schema.COLUMNS a
           WHERE a.TABLE_SCHEMA = p_s2 AND a.TABLE_NAME = p_t2
             AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS b
                              WHERE b.TABLE_SCHEMA = p_s1 AND b.TABLE_NAME = p_t1 AND b.COLUMN_NAME = a.COLUMN_NAME
                                AND b.ORDINAL_POSITION = a.ORDINAL_POSITION AND b.COLUMN_TYPE = a.COLUMN_TYPE));
END$$

DELIMITER ;
