DROP PROCEDURE IF EXISTS _load_check;

DELIMITER $$

-- Read the server load once. p_reason is NULL when every limit given is respected (a NULL limit is not checked),
-- else a short text such as 'Threads_running 12 > 5' or 'history list length 900 > 500'. A value that cannot be
-- read (no row, no privilege, performance_schema off) counts as not exceeded. Threads_running comes from
-- performance_schema.global_status on MySQL and from information_schema.GLOBAL_STATUS on MariaDB, where
-- performance_schema is off by default; the table name is chosen at run time, so the routine compiles on both.
-- The history list length is the InnoDB metric trx_rseg_history_len.
-- Test hooks: when the session variable @partman_test_threads_running or @partman_test_history_length is not NULL,
-- it replaces the value read from the server.
CREATE PROCEDURE _load_check(IN p_max_threads INT, IN p_max_history BIGINT, OUT p_reason VARCHAR(255))
BEGIN
  DECLARE v_threads, v_hist BIGINT;
  -- an unreadable value stays NULL: not exceeded
  DECLARE CONTINUE HANDLER FOR SQLEXCEPTION DO 0;

  SET p_reason = NULL;
  IF p_max_threads IS NOT NULL THEN
    IF @partman_test_threads_running IS NOT NULL THEN
      SET v_threads = @partman_test_threads_running;
    ELSE
      SET @partman_lc = NULL;
      SET @partman_lq = CONCAT('SELECT CAST(VARIABLE_VALUE AS SIGNED) INTO @partman_lc FROM ',
                               IF(_server_flavor() = 'mariadb', 'information_schema.GLOBAL_STATUS', 'performance_schema.global_status'),
                               ' WHERE VARIABLE_NAME = ''Threads_running''');
      PREPARE partman_lq FROM @partman_lq;
      EXECUTE partman_lq;
      DEALLOCATE PREPARE partman_lq;
      SET v_threads = @partman_lc;
    END IF;
    IF v_threads IS NOT NULL AND v_threads > p_max_threads THEN
      SET p_reason = CONCAT('Threads_running ', v_threads, ' > ', p_max_threads);
    END IF;
  END IF;
  IF p_reason IS NULL AND p_max_history IS NOT NULL THEN
    IF @partman_test_history_length IS NOT NULL THEN
      SET v_hist = @partman_test_history_length;
    ELSE
      SELECT `COUNT` INTO v_hist FROM information_schema.INNODB_METRICS WHERE `NAME` = 'trx_rseg_history_len';
    END IF;
    IF v_hist IS NOT NULL AND v_hist > p_max_history THEN
      SET p_reason = CONCAT('history list length ', v_hist, ' > ', p_max_history);
    END IF;
  END IF;
END$$

DELIMITER ;
