DROP PROCEDURE IF EXISTS _convert_verify_core;

DELIMITER $$

-- Behind convert_verify and convert_cutover: count rows and checksum the rows of schema.table (source) and of the
-- other table (new), the same WHERE on both, and log one convert_verify row (ok or error) for p_cfg.
-- p_expr: the comma list of column expressions to checksum, NULL = the first 16 columns of the source (binary types as
-- HEX: CAST AS CHAR of bytes that are not text is NULL, the same for any value).
-- p_where: a condition on both tables or NULL. p_checksum 0 = only count. It raises nothing about the comparison:
-- p_ok is 1 when equal, p_msg says what was compared or the first check that differs ("row_count: ..." or "checksum: ...").
-- It reads only: no lock beyond the consistent read of each statement.
CREATE PROCEDURE _convert_verify_core(IN p_cfg INT UNSIGNED, IN p_ss VARCHAR(64), IN p_st VARCHAR(64),
                                      IN p_ns VARCHAR(64), IN p_nt VARCHAR(64), IN p_expr TEXT, IN p_where TEXT,
                                      IN p_checksum TINYINT, OUT p_rows_s BIGINT, OUT p_rows_n BIGINT,
                                      OUT p_ck_s DECIMAL(40,0), OUT p_ck_n DECIMAL(40,0), OUT p_ok TINYINT,
                                      OUT p_msg TEXT)
BEGIN
  DECLARE v_expr TEXT DEFAULT p_expr;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;
  DECLARE v_sum TEXT;
  DECLARE v_w TEXT DEFAULT IF(p_where IS NULL OR p_where = '', '', CONCAT(' WHERE (', p_where, ')'));
  DECLARE v_sql_s, v_sql_n TEXT;

  IF p_checksum AND v_expr IS NULL THEN
    SET SESSION group_concat_max_len = 65536;
    SELECT GROUP_CONCAT(CONCAT('IFNULL(', IF(DATA_TYPE IN ('binary', 'varbinary', 'tinyblob', 'blob', 'mediumblob', 'longblob'),
                                             CONCAT('HEX(', _qi(COLUMN_NAME), ')'), CONCAT('CAST(', _qi(COLUMN_NAME), ' AS CHAR)')),
                               ', ''<null>'')') ORDER BY ORDINAL_POSITION SEPARATOR ',')
      INTO v_expr
      FROM information_schema.COLUMNS
     WHERE TABLE_SCHEMA = p_ss AND TABLE_NAME = p_st AND ORDINAL_POSITION <= 16;
    SET SESSION group_concat_max_len = v_old_gcml;
  END IF;
  SET v_sum = IF(p_checksum, CONCAT('COALESCE(SUM(CRC32(CONCAT_WS(''|'', ', v_expr, '))), 0)'), '0');
  SET v_sql_s = CONCAT('SELECT COUNT(*), ', v_sum, ' INTO @partman_cv_rows, @partman_cv_ck FROM ', _qi(p_ss), '.', _qi(p_st), v_w),
      v_sql_n = CONCAT('SELECT COUNT(*), ', v_sum, ' INTO @partman_cv_rows, @partman_cv_ck FROM ', _qi(p_ns), '.', _qi(p_nt), v_w);

  SET @partman_cv_sql = v_sql_s;
  PREPARE partman_cv FROM @partman_cv_sql;
  EXECUTE partman_cv;
  DEALLOCATE PREPARE partman_cv;
  SET p_rows_s = @partman_cv_rows, p_ck_s = @partman_cv_ck;
  SET @partman_cv_sql = v_sql_n;
  PREPARE partman_cv FROM @partman_cv_sql;
  EXECUTE partman_cv;
  DEALLOCATE PREPARE partman_cv;
  SET p_rows_n = @partman_cv_rows, p_ck_n = @partman_cv_ck;
  SET @partman_cv_sql = NULL;

  IF p_checksum = 0 THEN
    SET p_ck_s = NULL, p_ck_n = NULL;
  END IF;
  IF p_rows_s <> p_rows_n THEN
    SET p_ok = 0, p_msg = CONCAT('row_count: source ', p_rows_s, ', new ', p_rows_n);
  ELSEIF p_checksum AND p_ck_s <> p_ck_n THEN
    SET p_ok = 0, p_msg = CONCAT('checksum: source ', p_ck_s, ', new ', p_ck_n, ' over ', p_rows_s, ' rows');
  ELSE
    SET p_ok = 1, p_msg = CONCAT('row_count ', p_rows_s, IF(p_checksum, ' and checksum equal', ' equal (no checksum)'),
                                 IF(v_w = '', '', CONCAT(' where ', p_where)));
  END IF;
  CALL _log(p_cfg, 'convert_verify', IF(p_ok, 'ok', 'error'), v_sql_s,
            CONCAT(p_ss, '.', p_st, ' vs ', p_ns, '.', p_nt, ': ', p_msg));
END$$

DELIMITER ;
