DROP PROCEDURE IF EXISTS check_unique;

DELIMITER $$

-- Informative: every PRIMARY and UNIQUE key of a managed table (NULL = all managed tables), with what
-- partitioning means for it. Result set and partman.partman_result, one row per key:
--   table_schema, table_name, key_name, key_columns (in key order, comma separated),
--   control_in_key (1/0), control_is_last (1/0: the control column is the last column of the key), note
-- MySQL refuses a unique key that lacks a partitioning column, so control_in_key is 1 for a table that
-- is partitioned. A key that is only the control column is unique across the whole table. In any
-- other key the columns besides the control column are unique only together with it: the same value can
-- appear in several partitions, or under another control value, and nothing in MySQL prevents it.
-- Nothing is scanned; to look for duplicates run a GROUP BY ... HAVING COUNT(*) > 1 on those columns.
CREATE PROCEDURE check_unique(IN p_table VARCHAR(261))
BEGIN
  DECLARE v_one INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;
  -- a failed statement must not leave the caller's session with the raised group_concat_max_len
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET SESSION group_concat_max_len = v_old_gcml;
    RESIGNAL;
  END;

  IF p_table IS NOT NULL AND v_one IS NULL THEN
    CALL _fail(CONCAT('not managed: ', p_table));
  END IF;
  SET SESSION group_concat_max_len = 65536;
  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    table_schema    VARCHAR(64) NOT NULL,
    table_name      VARCHAR(64) NOT NULL,
    key_name        VARCHAR(64) NOT NULL,
    key_columns     TEXT NOT NULL,
    control_in_key  TINYINT NOT NULL,
    control_is_last TINYINT NOT NULL,
    note            TEXT NOT NULL
  );
  -- STATISTICS.EXPRESSION (functional key parts) is MySQL 8 only, and a query that names it does not parse on
  -- MariaDB: the statement is built here and run as dynamic SQL.
  SET @partman_one = v_one;
  SET @partman_q = CONCAT(
    '  INSERT INTO partman_result ',
    '  SELECT k.table_schema, k.table_name, k.key_name, k.key_columns, k.in_key, k.is_last, ',
    '         CASE ',
    '           WHEN NOT k.in_key THEN ',
    '             CONCAT(''control column '', k.control_column, '' is not in this key; MySQL refuses such a key on a partitioned table'') ',
    '           WHEN k.n_cols = 1 THEN ',
    '             ''unique on the control column alone: enforced across all partitions'' ',
    '           ELSE ',
    '             CONCAT(''unique only together with '', k.control_column, ',
    '                    '': a value of the other columns can repeat in another partition or under another '', ',
    '                    k.control_column, '' value'') ',
    '         END ',
    '    FROM (SELECT c.table_schema, c.table_name, c.control_column, s.INDEX_NAME AS key_name, ',
    '                 GROUP_CONCAT(',
    IF(_server_flavor() = 'mysql', 'COALESCE(s.COLUMN_NAME, CONCAT(''('', s.EXPRESSION, '')''))', 's.COLUMN_NAME'),
    ' ORDER BY s.SEQ_IN_INDEX) AS key_columns, ',
    '                 COUNT(*) AS n_cols, ',
    '                 COALESCE(MAX(s.COLUMN_NAME = c.control_column), 0) AS in_key, ',
    '                 COALESCE(MAX(CASE WHEN s.COLUMN_NAME = c.control_column THEN s.SEQ_IN_INDEX END) = COUNT(*), 0) AS is_last ',
    '            FROM part_config AS c ',
    '            JOIN information_schema.STATISTICS AS s ',
    '              ON s.TABLE_SCHEMA = c.table_schema AND s.TABLE_NAME = c.table_name AND s.NON_UNIQUE = 0 ',
    '           WHERE @partman_one IS NULL OR c.id = @partman_one ',
    '           GROUP BY c.table_schema, c.table_name, c.control_column, s.INDEX_NAME) AS k ');
  PREPARE partman_q FROM @partman_q;
  EXECUTE partman_q;
  DEALLOCATE PREPARE partman_q;
  SET SESSION group_concat_max_len = v_old_gcml;
  CALL _emit_result('table_schema, table_name, (key_name <> ''PRIMARY''), key_name');
END$$

DELIMITER ;
