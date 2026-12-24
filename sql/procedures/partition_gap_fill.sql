DROP PROCEDURE IF EXISTS partition_gap_fill;

DELIMITER $$

-- Split every partition that spans more than one interval into interval-sized partitions (REORGANIZE
-- PARTITION), for example the wide partition left by a table that was partitioned by hand. The first
-- partition (no lower bound) and pmax are never split. A partition with more than pmax_repair_max_rows
-- rows is refused with an alert in part_log and the message in the result, and left as it is, as are
-- partitions whose pieces would pass max_partitions_per_run, 8192 partitions in the table, or reuse the
-- name of another partition, and in a real run while a transaction open longer than long_trx_threshold holds a
-- metadata lock on the table. Pieces start at the lower bound and step by the interval; the last
-- one ends at the old upper bound. Logged as gap_fill. Result set and partman.partman_result, one row
-- per statement or refusal: action, statement, message (statement is NULL on a refusal).
-- A real run holds GET_LOCK('partman.maintenance') like the scheduled run does (waiting up to the table's
-- lock_wait_timeout, then raising an error); a dry run takes no lock. A real run also takes
-- GET_LOCK('partman_data_<id>', 0); a real or dry run is refused while partition_data_proc or
-- undo_partition_proc is unfinished on the table.
-- p_dry_run 1 only returns the statements. Without p_dry_run the result set is not sent; read partman_result.
-- A p_dry_run other than 0, 1 or NULL is refused before anything runs.
CREATE PROCEDURE partition_gap_fill(IN p_table VARCHAR(261), IN p_dry_run TINYINT)
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_schema, v_table, v_name VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_ptype, v_unit VARCHAR(8);
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch VARCHAR(16);
  DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
  DECLARE v_interval VARCHAR(32);
  DECLARE v_maxrun, v_lwt INT UNSIGNED;
  DECLARE v_limit BIGINT UNSIGNED;
  DECLARE v_n, v_k, v_j, v_np, v_total, v_i_lo, v_i_hi, v_pos, v_max_pos BIGINT;
  DECLARE v_fq, v_msg TEXT;
  DECLARE v_list, v_sql LONGTEXT;
  DECLARE v_ok, v_found BOOL;
  DECLARE v_sn BIGINT;

  DECLARE v_dd VARCHAR(255);
  DECLARE v_dts VARCHAR(32);
  DECLARE v_t_lo, v_t_hi, v_t_next DATETIME;
  DECLARE v_b_lo, v_b_hi VARCHAR(40);
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_dry BOOL DEFAULT COALESCE(p_dry_run, FALSE);
  DECLARE v_locked BOOL DEFAULT FALSE;
  DECLARE v_dlocked BOOL DEFAULT FALSE;
  DECLARE v_pd, v_undo TINYINT;
  DECLARE v_trx INT UNSIGNED;
  DECLARE v_blk VARCHAR(80);
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF v_dlocked THEN
      DO RELEASE_LOCK(CONCAT('partman_data_', v_id));
    END IF;
    IF v_locked THEN
      DO RELEASE_LOCK('partman.maintenance');
    END IF;
    SET SESSION lock_wait_timeout = v_old_lwt;
    CALL _tz_leave(v_old_tz);
    RESIGNAL;
  END;

  IF p_dry_run IS NOT NULL AND p_dry_run NOT IN (0, 1) THEN
    CALL _fail('dry_run must be 0, 1 or NULL');
  END IF;
  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  SET @partman_run_id = NULL;
  SELECT table_schema, table_name, control_type, partition_type, partition_interval,
         max_partitions_per_run, lock_wait_timeout, LEAST(pmax_repair_max_rows, 9223372036854775806), partition_method, epoch,
         sub_partitions, partition_data_directory, datetime_string, long_trx_threshold
    INTO v_schema, v_table, v_ctype, v_ptype, v_interval, v_maxrun, v_lwt, v_limit, v_pm, v_epoch,
         v_sn, v_dd, v_dts, v_trx
    FROM part_config WHERE id = v_id;
  SET v_lwt = LEAST(GREATEST(v_lwt, 1), 3600);
  CALL _parse_interval(v_ptype, v_interval, v_n, v_unit);
  SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table));

  IF NOT v_dry THEN
    IF COALESCE(GET_LOCK('partman.maintenance', v_lwt), 0) <> 1 THEN
      CALL _fail('a maintenance run or another manual call holds the lock partman.maintenance; try again later');
    END IF;
    SET v_locked = TRUE;
    -- the lock of partition_data_proc and undo_partition_proc
    IF COALESCE(GET_LOCK(CONCAT('partman_data_', v_id), 0), 0) <> 1 THEN
      CALL _fail('another partition_data_proc or undo_partition_proc is running for this table');
    END IF;
    SET v_dlocked = TRUE;
  END IF;
  SELECT partition_data_in_progress, undo_in_progress INTO v_pd, v_undo FROM part_config WHERE id = v_id;
  IF v_pd OR v_undo THEN
    CALL _fail('partition_data_proc or undo_partition_proc has not finished on this table');
  END IF;

  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    action    VARCHAR(32) NOT NULL,
    statement LONGTEXT NULL,
    message   TEXT NULL
  );

  -- bounds are read and written in the time zone of the table
  CALL _tz_enter(v_id);
  CALL _bounds(v_id, 0);
  SELECT COUNT(*), COALESCE(MAX(pos), 0) INTO v_total, v_max_pos FROM _partition_bounds;
  SET v_pos = 0;
  pos_loop: WHILE v_pos < v_max_pos DO
    SET v_pos = v_pos + 1;
    SET v_found = FALSE, v_name = NULL, v_t_lo = NULL, v_t_hi = NULL, v_i_lo = NULL, v_i_hi = NULL;
    SELECT TRUE, name, lower_t, upper_t, lower_i, upper_i
      INTO v_found, v_name, v_t_lo, v_t_hi, v_i_lo, v_i_hi
      FROM _partition_bounds
     WHERE pos = v_pos AND NOT is_pmax AND lower_text IS NOT NULL AND upper_text IS NOT NULL;
    IF NOT v_found THEN
      ITERATE pos_loop;
    END IF;

    IF v_ptype = 'time' THEN
      -- Nothing to split when one interval reaches the upper bound, or when the first piece ends at the
      -- same bound as the partition (the rest would be zero-width: the hour skipped in spring)
      IF _time_add(v_t_lo, v_n, v_unit) IS NULL THEN
        CALL _fail('partition boundary is past the supported DATETIME range');
      END IF;
      IF _time_add(v_t_lo, v_n, v_unit) >= v_t_hi THEN
        ITERATE pos_loop;
      END IF;
      -- encoded only after the test above: a bound past the range of the method is an error
      CALL _encode_time(v_id, _time_add(v_t_lo, v_n, v_unit), v_b_lo);
      CALL _encode_time(v_id, v_t_hi, v_b_hi);
      IF v_b_lo IS NULL OR v_b_hi IS NULL THEN
        CALL _fail('time encoder returned NULL for a partition bound');
      END IF;
      IF v_b_lo = v_b_hi THEN
        ITERATE pos_loop;
      END IF;
      -- pieces: lower + j*n for j = 0.. while below the old upper bound
      SET v_k = _time_steps(v_t_lo, DATE_SUB(v_t_hi, INTERVAL 1 SECOND), v_n, v_unit) + 1;
    ELSE
      IF v_i_lo + v_n >= v_i_hi THEN
        ITERATE pos_loop;
      END IF;
      SET v_k = (v_i_hi - v_i_lo + v_n - 1) DIV v_n;
    END IF;

    IF v_k > v_maxrun THEN
      SET v_msg = CONCAT('partition ', v_name, ' needs ', v_k, ' pieces, more than max_partitions_per_run (',
                         v_maxrun, '); not split');
    ELSEIF (v_total + v_k - 1) * COALESCE(v_sn, 1) > 8192 THEN
      SET v_msg = CONCAT('partition ', v_name, ' not split: the table would exceed 8192 partitions');
    ELSE
      SET v_msg = NULL;
      SET @partman_rows = NULL;
      SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_rows FROM (SELECT 1 FROM ', v_fq,
                              ' PARTITION (', _qi(v_name), ') LIMIT ', v_limit + 1, ') AS x');
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      IF @partman_rows > v_limit THEN
        SET v_msg = CONCAT('partition ', v_name, ' holds more than pmax_repair_max_rows (', v_limit,
                           ') rows; not split');
      END IF;
    END IF;

    IF v_msg IS NULL THEN
      SET v_j = 0, v_list = '', v_np = 0;
      WHILE v_j < v_k DO
        IF v_ptype = 'time' THEN
          SET v_t_next = LEAST(_time_add(v_t_lo, (v_j + 1) * v_n, v_unit), v_t_hi);
          -- a zero-width piece (both ends give the same bound) is left out
          CALL _encode_time(v_id, _time_add(v_t_lo, v_j * v_n, v_unit), v_b_lo);
          CALL _encode_time(v_id, v_t_next, v_b_hi);
          IF v_b_lo IS NULL OR v_b_hi IS NULL THEN
            CALL _fail('time encoder returned NULL for a partition bound');
          END IF;
          IF v_b_lo <> v_b_hi THEN
            SET v_list = CONCAT(v_list, IF(v_list = '', '', ', '), 'PARTITION ',
                                _qi(_time_name(_time_add(v_t_lo, v_j * v_n, v_unit), v_unit, v_dts)),
                                ' VALUES LESS THAN (', v_b_hi, ')',
                                _part_place(_time_name(_time_add(v_t_lo, v_j * v_n, v_unit), v_unit, v_dts), v_sn, v_dd));
            SET v_np = v_np + 1;
          END IF;
        ELSE
          SET v_list = CONCAT(v_list, IF(v_j = 0, '', ', '), 'PARTITION ',
                              _qi(CONCAT('p', v_i_lo + v_j * v_n)), ' VALUES LESS THAN (',
                              LEAST(v_i_lo + (v_j + 1) * v_n, v_i_hi), ')',
                              _part_place(CONCAT('p', v_i_lo + v_j * v_n), v_sn, v_dd));
          SET v_np = v_np + 1;
        END IF;
        SET v_j = v_j + 1;
      END WHILE;
      -- a piece may not take the name of another partition
      IF EXISTS (SELECT 1 FROM _partition_bounds WHERE name <> v_name
                  AND LOCATE(CONCAT('PARTITION ', _qi(name), ' VALUES'), v_list) > 0) THEN
        SET v_msg = CONCAT('partition ', v_name, ' not split: a piece would take the name of another partition');
      END IF;
    END IF;

    -- the check of _maintain_core: behind such a transaction the ALTER would queue, and every new query behind it
    IF v_msg IS NULL AND NOT v_dry AND v_trx > 0 THEN
      SET v_blk = NULL;
      BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET v_blk = NULL;
        -- SYSDATE() is the real clock; NOW() follows SET timestamp. trx_started is in the server's time zone,
        -- the session may be in another one (the table's)
        SET v_blk = (SELECT th.PROCESSLIST_ID
                       FROM performance_schema.metadata_locks AS ml
                       JOIN performance_schema.threads AS th ON th.THREAD_ID = ml.OWNER_THREAD_ID
                       JOIN information_schema.INNODB_TRX AS trx ON trx.trx_mysql_thread_id = th.PROCESSLIST_ID
                      WHERE ml.OBJECT_TYPE = 'TABLE' AND ml.LOCK_STATUS = 'GRANTED'
                        AND ml.OBJECT_SCHEMA = v_schema
                        AND ml.OBJECT_NAME = v_table
                        AND th.PROCESSLIST_ID <> CONNECTION_ID()
                        AND TIMESTAMPDIFF(SECOND, trx.trx_started, CONVERT_TZ(SYSDATE(), @@SESSION.time_zone, 'SYSTEM')) > v_trx
                      ORDER BY trx.trx_started
                      LIMIT 1);
      END;
      IF v_blk IS NOT NULL THEN
        SET v_msg = CONCAT('partition ', v_name, ' not split: session ', v_blk,
                           ' holds a metadata lock in a long transaction');
      END IF;
    END IF;

    IF v_msg IS NOT NULL THEN
      CALL _log(v_id, 'gap_fill', 'alert', NULL, v_msg);
      INSERT INTO partman_result VALUES ('gap_fill', NULL, v_msg);
      ITERATE pos_loop;
    END IF;

    SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' REORGANIZE PARTITION ', _qi(v_name), ' INTO (', v_list, ')');
    SET SESSION lock_wait_timeout = v_lwt;
    CALL _exec(v_id, 'gap_fill', v_sql, v_dry, v_ok, v_msg);
    SET SESSION lock_wait_timeout = v_old_lwt;
    IF NOT v_ok THEN
      CALL _fail(v_msg);
    END IF;
    INSERT INTO partman_result VALUES ('gap_fill', v_sql, NULL);
    SET v_total = v_total + v_np - 1;
  END WHILE;

  CALL _tz_leave(v_old_tz);
  IF v_dlocked THEN
    DO RELEASE_LOCK(CONCAT('partman_data_', v_id));
  END IF;
  IF v_locked THEN
    DO RELEASE_LOCK('partman.maintenance');
  END IF;
  IF v_dry THEN
    CALL _emit_result(NULL);
  END IF;
END$$

DELIMITER ;
