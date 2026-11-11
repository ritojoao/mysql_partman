DROP PROCEDURE IF EXISTS drop_partition_time;

DELIMITER $$

-- Apply retention once to a time table, now, without changing part_config. A NULL argument means the
-- configured value; with no retention configured and none given it raises an error. The last partition
-- before pmax (the last one when there is no pmax) is never removed. p_keep_table 1 exchanges the partitions
-- into archive tables (in p_retention_schema, default the table's schema), 0 drops them. p_dry_run 1 returns
-- the statements (action, statement, message) without running them. Logged as retention, like maintenance does.
CREATE PROCEDURE drop_partition_time(IN p_table VARCHAR(261), IN p_retention VARCHAR(32), IN p_keep_table TINYINT,
                                   IN p_retention_schema VARCHAR(64), IN p_dry_run BOOL)
BEGIN
  CALL _drop_partition(p_table, 'time', p_retention, p_keep_table, p_retention_schema, COALESCE(p_dry_run, FALSE), NULL, NULL);
END$$

DELIMITER ;
