DROP PROCEDURE IF EXISTS _convert_gone;

DELIMITER $$

-- Behind _convert_swap, going forward: how many rows of p_new, the partitioned table, have no row in p_old, the plain
-- one. Such a row was deleted from p_old after it was copied (or was written to p_new by something else).
-- The keys come from two places: the temporary table partman_tail_keys (what p_new held before the RENAME, from the
-- watermark up), of which a key that p_new no longer holds does not count; and, when p_low is not NULL, the rows of
-- p_new for which p_low holds (a condition on the alias n: the keys below the watermark).
-- p_kjoin and p_join are the primary key matches 'k.a = o.a AND ...' and 'n.a = o.a AND ...'. When there are such rows,
-- the first 10 keys go to part_log (binary and BIT columns in hexadecimal, the columns of one key joined with '/');
-- nothing is changed.
CREATE PROCEDURE _convert_gone(IN p_cfg INT UNSIGNED, IN p_schema VARCHAR(64), IN p_old VARCHAR(64),
                               IN p_new VARCHAR(64), IN p_kjoin TEXT, IN p_join TEXT, IN p_low TEXT, OUT p_n BIGINT)
BEGIN
  DECLARE v_kpk, v_npk, v_dpk, v_show TEXT;
  DECLARE v_from, v_miss TEXT;

  SELECT GROUP_CONCAT(CONCAT('k.', _qi(s.COLUMN_NAME)) ORDER BY s.SEQ_IN_INDEX SEPARATOR ', '),
         GROUP_CONCAT(CONCAT('n.', _qi(s.COLUMN_NAME)) ORDER BY s.SEQ_IN_INDEX SEPARATOR ', '),
         GROUP_CONCAT(CONCAT('g.', _qi(s.COLUMN_NAME)) ORDER BY s.SEQ_IN_INDEX SEPARATOR ', '),
         GROUP_CONCAT(CONCAT(IF(c.DATA_TYPE IN ('bit', 'binary', 'varbinary', 'tinyblob', 'blob', 'mediumblob', 'longblob'),
                                'HEX(', 'CONCAT('),
                             'g.', _qi(s.COLUMN_NAME), ')') ORDER BY s.SEQ_IN_INDEX SEPARATOR ', ')
    INTO v_kpk, v_npk, v_dpk, v_show
    FROM information_schema.STATISTICS AS s
    JOIN information_schema.COLUMNS AS c
      ON c.TABLE_SCHEMA = s.TABLE_SCHEMA AND c.TABLE_NAME = s.TABLE_NAME AND c.COLUMN_NAME = s.COLUMN_NAME
   WHERE s.TABLE_SCHEMA = p_schema AND s.TABLE_NAME = p_old AND s.INDEX_NAME = 'PRIMARY';
  SET v_miss = CONCAT(' AND NOT EXISTS (SELECT 1 FROM ', _qi(p_schema), '.', _qi(p_old), ' o WHERE ');
  SET v_from = CONCAT(' FROM (SELECT ', v_kpk, ' FROM partman_tail_keys k WHERE EXISTS (SELECT 1 FROM ',
                      _qi(p_schema), '.', _qi(p_new), ' o WHERE ', p_kjoin, ')', v_miss, p_kjoin, ')',
                      IF(p_low IS NULL, '',
                         CONCAT(' UNION ALL SELECT ', v_npk, ' FROM ', _qi(p_schema), '.', _qi(p_new), ' n WHERE ', p_low,
                                v_miss, p_join, ')')),
                      ') AS g');
  SET @partman_cv_n = NULL;
  SET @partman_cv_sql = CONCAT('SELECT COUNT(*) INTO @partman_cv_n', v_from);
  PREPARE partman_cv FROM @partman_cv_sql;
  EXECUTE partman_cv;
  DEALLOCATE PREPARE partman_cv;
  SET p_n = @partman_cv_n;
  IF p_n > 0 THEN
    SET @partman_cv_keys = NULL;
    SET @partman_cv_sql = CONCAT('SELECT GROUP_CONCAT(ky SEPARATOR '', '') INTO @partman_cv_keys FROM (SELECT CONCAT_WS(''/'', ',
                                 v_show, ') AS ky', v_from, ' ORDER BY ', v_dpk, ' LIMIT 10) AS d');
    PREPARE partman_cv FROM @partman_cv_sql;
    EXECUTE partman_cv;
    DEALLOCATE PREPARE partman_cv;
    CALL _log(p_cfg, 'convert_cutover', 'error', NULL,
              CONCAT(p_n, ' rows of ', p_new, ' are not in ', p_old, ': deleted there after the copy, or written to ', p_new,
                     ' by something else. Delete them from ', p_new, ' unless they belong there; first keys: ',
                     LEFT(COALESCE(@partman_cv_keys, '?'), 1000)));
  END IF;
  SET @partman_cv_sql = NULL, @partman_cv_keys = NULL, @partman_cv_n = NULL;
END$$

DELIMITER ;
