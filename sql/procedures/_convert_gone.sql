DROP PROCEDURE IF EXISTS _convert_gone;

DELIMITER $$

-- Behind _convert_swap, going forward: how many keys of the temporary table partman_tail_keys (what the new table held
-- before the RENAME) have no row in p_old, the plain table. Such a row was deleted from p_old after it was copied.
-- p_kjoin is the primary key match, 'k.a = o.a AND ...'. When there are such keys, the first 10 go to part_log (binary
-- columns in hexadecimal, the columns of one key joined with '/'); nothing is changed.
CREATE PROCEDURE _convert_gone(IN p_cfg INT UNSIGNED, IN p_schema VARCHAR(64), IN p_old VARCHAR(64),
                               IN p_kjoin TEXT, OUT p_n BIGINT)
BEGIN
  DECLARE v_kpk, v_show TEXT;
  DECLARE v_from TEXT;

  SET v_from = CONCAT(' FROM partman_tail_keys k WHERE NOT EXISTS (SELECT 1 FROM ', _qi(p_schema), '.', _qi(p_old),
                      ' o WHERE ', p_kjoin, ')');
  SET @partman_cv_n = NULL;
  SET @partman_cv_sql = CONCAT('SELECT COUNT(*) INTO @partman_cv_n', v_from);
  PREPARE partman_cv FROM @partman_cv_sql;
  EXECUTE partman_cv;
  DEALLOCATE PREPARE partman_cv;
  SET p_n = @partman_cv_n;
  IF p_n > 0 THEN
    SELECT GROUP_CONCAT(CONCAT('k.', _qi(s.COLUMN_NAME)) ORDER BY s.SEQ_IN_INDEX SEPARATOR ', '),
           GROUP_CONCAT(CONCAT(IF(c.DATA_TYPE IN ('binary', 'varbinary', 'tinyblob', 'blob', 'mediumblob', 'longblob'), 'HEX(', 'CONCAT('),
                               'k.', _qi(s.COLUMN_NAME), ')') ORDER BY s.SEQ_IN_INDEX SEPARATOR ', ')
      INTO v_kpk, v_show
      FROM information_schema.STATISTICS AS s
      JOIN information_schema.COLUMNS AS c
        ON c.TABLE_SCHEMA = s.TABLE_SCHEMA AND c.TABLE_NAME = s.TABLE_NAME AND c.COLUMN_NAME = s.COLUMN_NAME
     WHERE s.TABLE_SCHEMA = p_schema AND s.TABLE_NAME = p_old AND s.INDEX_NAME = 'PRIMARY';
    SET @partman_cv_keys = NULL;
    SET @partman_cv_sql = CONCAT('SELECT GROUP_CONCAT(ky SEPARATOR '', '') INTO @partman_cv_keys FROM (SELECT CONCAT_WS(''/'', ',
                                 v_show, ') AS ky', v_from, ' ORDER BY ', v_kpk, ' LIMIT 10) AS d');
    PREPARE partman_cv FROM @partman_cv_sql;
    EXECUTE partman_cv;
    DEALLOCATE PREPARE partman_cv;
    CALL _log(p_cfg, 'convert_cutover', 'error', NULL,
              CONCAT(p_n, ' rows copied to the new table are not in ', p_old, ' any more: they were deleted there after the copy. ',
                     'Delete them from the new table too; first keys: ', LEFT(COALESCE(@partman_cv_keys, '?'), 1000)));
  END IF;
  SET @partman_cv_sql = NULL, @partman_cv_keys = NULL, @partman_cv_n = NULL;
END$$

DELIMITER ;
