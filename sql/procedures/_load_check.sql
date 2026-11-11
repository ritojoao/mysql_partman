DROP PROCEDURE IF EXISTS _load_check;

DELIMITER $$

-- Read the server load once. p_reason is NULL when every limit given is respected (a NULL limit is not checked),
-- else a short text such as 'Threads_running 12 > 5' or 'history list length 900 > 500'. The external throttle flag
-- (part_throttle, set by throttle_set, see _throttle_reason) is read on every call, whatever limits are given, and
-- comes first: while it is on p_reason is 'throttled: <reason>' (the reason cut to 200 characters). The flag fails
-- closed: when reading it raises an error (table missing, privilege lost) p_reason is 'throttled: the throttle flag
-- cannot be read'. Any other value that cannot be read (no row, no privilege, performance_schema off) counts as not
-- exceeded. Threads_running comes from
-- performance_schema.global_status on MySQL and from information_schema.GLOBAL_STATUS on MariaDB, where
-- performance_schema is off by default; the table name is chosen at run time, so the routine compiles on both.
-- The history list length is the InnoDB metric trx_rseg_history_len. The applier queue is the largest
-- COUNT_TRANSACTIONS_REMOTE_IN_APPLIER_QUEUE of performance_schema.replication_group_member_stats (Group
-- Replication, InnoDB Cluster): MySQL only, read with dynamic SQL so that MariaDB never parses the table name. On
-- MariaDB it is not read; on a MySQL server without Group Replication the table is empty and MAX is NULL.
-- Test hooks: while the setting test_hooks is 'on' (_test_hooks_on; off by default, writable only by an administrator
-- of partman) and the session variable @partman_test_threads_running, @partman_test_history_length or
-- @partman_test_applier_queue is not NULL, it replaces the value read from the server. With the setting off the
-- variables are ignored.
CREATE PROCEDURE _load_check(IN p_max_threads INT, IN p_max_history BIGINT, IN p_max_applier BIGINT, OUT p_reason VARCHAR(255))
BEGIN
  DECLARE v_threads, v_hist, v_applier BIGINT;
  DECLARE v_flag VARCHAR(255);
  DECLARE v_hooks TINYINT(1) DEFAULT 0;
  -- an unreadable value stays NULL: not exceeded
  DECLARE CONTINUE HANDLER FOR SQLEXCEPTION DO 0;

  SET p_reason = NULL;
  SET v_hooks = _test_hooks_on();
  -- the flag read fails closed: when it raises (part_throttle missing after a partial upgrade, privilege lost) the
  -- run is held, because an unreadable flag must not mean "not paused"; this handler covers the flag read only
  BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION SET p_reason = 'throttled: the throttle flag cannot be read';
    SET v_flag = _throttle_reason();
    IF v_flag IS NOT NULL THEN
      SET p_reason = CONCAT('throttled: ', LEFT(v_flag, 200));
    END IF;
  END;
  IF p_reason IS NULL AND p_max_threads IS NOT NULL THEN
    IF v_hooks = 1 AND @partman_test_threads_running IS NOT NULL THEN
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
    IF v_hooks = 1 AND @partman_test_history_length IS NOT NULL THEN
      SET v_hist = @partman_test_history_length;
    ELSE
      SELECT `COUNT` INTO v_hist FROM information_schema.INNODB_METRICS WHERE `NAME` = 'trx_rseg_history_len';
    END IF;
    IF v_hist IS NOT NULL AND v_hist > p_max_history THEN
      SET p_reason = CONCAT('history list length ', v_hist, ' > ', p_max_history);
    END IF;
  END IF;
  IF p_reason IS NULL AND p_max_applier IS NOT NULL THEN
    IF v_hooks = 1 AND @partman_test_applier_queue IS NOT NULL THEN
      SET v_applier = @partman_test_applier_queue;
    ELSEIF _server_flavor() <> 'mariadb' THEN
      SET @partman_lc = NULL;
      SET @partman_lq = 'SELECT MAX(COUNT_TRANSACTIONS_REMOTE_IN_APPLIER_QUEUE) INTO @partman_lc FROM performance_schema.replication_group_member_stats';
      PREPARE partman_lq FROM @partman_lq;
      EXECUTE partman_lq;
      DEALLOCATE PREPARE partman_lq;
      SET v_applier = @partman_lc;
    END IF;
    IF v_applier IS NOT NULL AND v_applier > p_max_applier THEN
      SET p_reason = CONCAT('applier queue ', v_applier, ' > ', p_max_applier);
    END IF;
  END IF;
END$$

DELIMITER ;
