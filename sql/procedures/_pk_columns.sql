DROP PROCEDURE IF EXISTS _pk_columns;

DELIMITER $$

-- The primary key of a table, for keyset pagination (partition_data_proc, undo_partition_proc):
--   p_cols   quoted column list in key order, `a`, `b`
--   p_desc   the same with DESC after each column
--   p_arr    JSON_ARRAY(CAST(`a` AS CHAR), ...) : the key of a row as a JSON array of strings
--   p_isnum  '1,0': per column, 1 when the value can be written as a number literal
--   p_n      number of columns
-- Raises an error when the table has no primary key, or a key column whose text form does not sort and
-- compare like the column (binary, blob, float, double, bit, json, enum, set, geometry).
CREATE PROCEDURE _pk_columns(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), OUT p_cols TEXT, OUT p_desc TEXT,
                             OUT p_arr TEXT, OUT p_isnum VARCHAR(64), OUT p_n INT)
BEGIN
  DECLARE v_bad VARCHAR(64);
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;

  SET SESSION group_concat_max_len = 65536;
  SELECT COUNT(*),
         GROUP_CONCAT(_qi(s.COLUMN_NAME) ORDER BY s.SEQ_IN_INDEX SEPARATOR ', '),
         GROUP_CONCAT(CONCAT(_qi(s.COLUMN_NAME), ' DESC') ORDER BY s.SEQ_IN_INDEX SEPARATOR ', '),
         CONCAT('JSON_ARRAY(', GROUP_CONCAT(CONCAT('CAST(', _qi(s.COLUMN_NAME), ' AS CHAR)') ORDER BY s.SEQ_IN_INDEX SEPARATOR ', '), ')'),
         GROUP_CONCAT(IF(c.DATA_TYPE IN ('tinyint', 'smallint', 'mediumint', 'int', 'bigint', 'decimal', 'year'), '1', '0')
                      ORDER BY s.SEQ_IN_INDEX SEPARATOR ','),
         MIN(IF(c.DATA_TYPE IN ('binary', 'varbinary', 'tinyblob', 'blob', 'mediumblob', 'longblob', 'float', 'double',
                                'bit', 'json', 'enum', 'set', 'geometry', 'point', 'linestring', 'polygon'),
                s.COLUMN_NAME, NULL))
    INTO p_n, p_cols, p_desc, p_arr, p_isnum, v_bad
    FROM information_schema.STATISTICS AS s
    JOIN information_schema.COLUMNS AS c
      ON c.TABLE_SCHEMA = s.TABLE_SCHEMA AND c.TABLE_NAME = s.TABLE_NAME AND c.COLUMN_NAME = s.COLUMN_NAME
   WHERE s.TABLE_SCHEMA = p_schema AND s.TABLE_NAME = p_table AND s.INDEX_NAME = 'PRIMARY';
  SET SESSION group_concat_max_len = v_old_gcml;
  IF p_n = 0 THEN
    CALL _fail(CONCAT('no primary key: ', p_schema, '.', p_table, '; batches are paged by it'));
  END IF;
  IF v_bad IS NOT NULL THEN
    CALL _fail(CONCAT('primary key column ', v_bad, ' has a type that cannot be paged (binary, float, enum...)'));
  END IF;
END$$

DELIMITER ;
