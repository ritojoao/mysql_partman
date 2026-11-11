DROP PROCEDURE IF EXISTS create_parent;

DELIMITER $$

-- Put a table under management. The short form of create_partition.
--   p_table    'schema.table', empty and unpartitioned, or already partitioned
--              by RANGE COLUMNS(p_column) with pmax VALUES LESS THAN (MAXVALUE) last
--   p_type     'time' (DATE/DATETIME/TIMESTAMP column) or 'id' (integer column); must match the column
--   p_interval '<n> second|minute|hour|day|week|month|year' (or hourly, daily, weekly, monthly, quarterly,
--              yearly), or an integer for id. Second, minute and hour intervals need a DATETIME or TIMESTAMP
--              column and must divide one day evenly. Stored as '<n> <unit>'.
--   p_premake  partitions to keep ahead of the current one (NULL = setting default_premake, 4; 0 is allowed)
CREATE PROCEDURE create_parent(IN p_table VARCHAR(261), IN p_column VARCHAR(64), IN p_type VARCHAR(8),
                               IN p_interval VARCHAR(32), IN p_premake INT)
BEGIN
  IF p_type IS NULL OR p_type NOT IN ('time', 'id') THEN
    CALL _fail('type must be ''time'' or ''id''');
  END IF;
  IF p_premake < 0 THEN
    CALL _fail('premake must be >= 0');
  END IF;
  CALL _create_partition(p_table, p_column, p_type, p_interval,
                         IF(p_premake IS NULL, '{}', CONCAT('{"premake": ', CAST(p_premake AS CHAR), '}')), 0);
END$$

DELIMITER ;
