DROP PROCEDURE IF EXISTS _create_until;

DELIMITER $$

-- Behind create_partition_time and create_partition_id: create every partition from the last bound up to
-- the one that holds the value, by splitting pmax, with the rules of maintenance.
--   p_kind  'time' (value in p_t) or 'id' (value in p_i); must match the table
-- Does nothing when the value is below the last bound (the partition exists). Raises an error, creating
-- nothing, when more than max_partitions_per_run partitions are needed, when the table would pass 8192
-- partitions, when pmax holds more than pmax_repair_max_rows rows (splitting copies them), or when the
-- layout is not "..., pmax VALUES LESS THAN (MAXVALUE)".
-- Partitions are added in statements of at most 400. Each statement is atomic, the call is not: when one fails,
-- the partitions of the earlier statements stay (DDL cannot be rolled back), the error says how many, and calling
-- again continues from the new last bound.
-- Unless p_bulk, no statement is run while a transaction open longer than long_trx_threshold holds a metadata
-- lock on the table, as in maintenance.
--   p_bulk  TRUE (partition_data_proc): the move needs the partitions, so max_partitions_per_run and the
--           pmax_repair_max_rows check do not apply; the 8192 limit still does
-- Unless p_bulk, it holds GET_LOCK('partman.maintenance') and GET_LOCK('partman_data_<id>', 0) and raises an error when
-- partition_data_proc or undo_partition_proc runs or is unfinished on the table.
-- p_t is local time in the time zone of the table for DATE, DATETIME and TIMESTAMP columns, UTC for epoch and UUID columns.
CREATE PROCEDURE _create_until(IN p_id INT UNSIGNED, IN p_kind VARCHAR(8), IN p_t DATETIME, IN p_i BIGINT, IN p_bulk BOOL)
proc: BEGIN
  DECLARE v_schema, v_table VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_ptype, v_unit VARCHAR(8);
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch VARCHAR(16);
  DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
  DECLARE v_interval VARCHAR(32);
  DECLARE v_maxrun, v_lwt INT UNSIGNED;
  DECLARE v_limit BIGINT UNSIGNED;
  DECLARE v_n, v_k, v_j, v_done, v_nparts, v_i_last, v_i_lo BIGINT;
  DECLARE v_pos INT;
  DECLARE v_fq, v_msg TEXT;
  DECLARE v_list, v_sql LONGTEXT;
  DECLARE v_ok BOOL;
  DECLARE v_haspmax TINYINT;
  DECLARE v_sn BIGINT;

  DECLARE v_dd VARCHAR(255);
  DECLARE v_dts VARCHAR(32);
  DECLARE v_t_last, v_t_lo, v_t_hi DATETIME;
  DECLARE v_b_lo, v_b_hi VARCHAR(40);
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_locked, v_dlocked BOOL DEFAULT FALSE;
  DECLARE v_pd, v_undo TINYINT;
  DECLARE v_trx INT UNSIGNED;
  DECLARE v_blk VARCHAR(80);
  DECLARE v_made, v_batch BIGINT DEFAULT 0;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF v_dlocked THEN
      DO RELEASE_LOCK(CONCAT('partman_data_', p_id));
    END IF;
    IF v_locked THEN
      DO RELEASE_LOCK('partman.maintenance');
    END IF;
    SET SESSION lock_wait_timeout = v_old_lwt;
    CALL _tz_leave(v_old_tz);
    RESIGNAL;
  END;

  SET @partman_run_id = NULL;
  SELECT table_schema, table_name, control_type, partition_type, partition_interval,
         max_partitions_per_run, lock_wait_timeout, LEAST(pmax_repair_max_rows, 9223372036854775806), partition_method, epoch, has_pmax,
         sub_partitions, partition_data_directory, datetime_string, long_trx_threshold
    INTO v_schema, v_table, v_ctype, v_ptype, v_interval, v_maxrun, v_lwt, v_limit, v_pm, v_epoch, v_haspmax,
         v_sn, v_dd, v_dts, v_trx
    FROM part_config WHERE id = p_id;
  SET v_lwt = LEAST(GREATEST(v_lwt, 1), 3600);
  IF v_ptype <> p_kind THEN
    CALL _fail(CONCAT('table is partitioned by ', v_ptype, ', use create_partition_', v_ptype));
  END IF;
  IF (p_kind = 'time' AND p_t IS NULL) OR (p_kind = 'id' AND p_i IS NULL) THEN
    CALL _fail('the value to create partitions up to is required');
  END IF;
  CALL _parse_interval(v_ptype, v_interval, v_n, v_unit);
  SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table));

  -- partition_data_proc (p_bulk) already holds the data lock and runs while its flag is set
  IF NOT p_bulk THEN
    IF COALESCE(GET_LOCK('partman.maintenance', v_lwt), 0) <> 1 THEN
      CALL _fail('a maintenance run or another manual call holds the lock partman.maintenance; try again later');
    END IF;
    SET v_locked = TRUE;
    -- the lock of partition_data_proc and undo_partition_proc
    IF COALESCE(GET_LOCK(CONCAT('partman_data_', p_id), 0), 0) <> 1 THEN
      CALL _fail('another partition_data_proc or undo_partition_proc is running for this table');
    END IF;
    SET v_dlocked = TRUE;
    SELECT partition_data_in_progress, undo_in_progress INTO v_pd, v_undo FROM part_config WHERE id = p_id;
    IF v_pd OR v_undo THEN
      CALL _fail('partition_data_proc or undo_partition_proc has not finished on this table');
    END IF;
  END IF;

  -- bounds are read and written in the time zone of the table
  CALL _tz_enter(p_id);
  CALL _bounds(p_id, 0);
  SELECT COUNT(*), MAX(pos) INTO v_nparts, v_pos FROM _partition_bounds;
  IF v_haspmax THEN
    IF v_nparts < 2 OR NOT EXISTS (SELECT 1 FROM _partition_bounds WHERE pos = v_pos AND is_pmax AND name = 'pmax') THEN
      CALL _fail('unexpected layout: the last partition must be pmax VALUES LESS THAN (MAXVALUE), after another one');
    END IF;
  ELSEIF v_nparts < 1 OR EXISTS (SELECT 1 FROM _partition_bounds WHERE is_pmax) THEN
    CALL _fail('unexpected layout: a MAXVALUE partition, but the table is configured without pmax (has_pmax = 0)');
  END IF;
  -- the highest bound of the partitions before pmax (list_columns: highest value + 1)
  SELECT MAX(upper_t), MAX(upper_i) INTO v_t_last, v_i_last FROM _partition_bounds WHERE NOT is_pmax;

  IF p_kind = 'time' THEN
    IF p_t < v_t_last THEN
      CALL _tz_leave(v_old_tz);
      IF v_dlocked THEN
        DO RELEASE_LOCK(CONCAT('partman_data_', p_id));
      END IF;
      IF v_locked THEN
        DO RELEASE_LOCK('partman.maintenance');
      END IF;
      LEAVE proc;
    END IF;
    SET v_k = _time_steps(v_t_last, p_t, v_n, v_unit) + 1;
    -- the last bound is checked first, so nothing is created when it is past DATETIME (the EXIT handler restores the zone)
    IF _time_add(v_t_last, v_k * v_n, v_unit) IS NULL THEN
      CALL _fail('partition boundary is past the supported DATETIME range; nothing created');
    END IF;
  ELSE
    IF p_i < v_i_last THEN
      CALL _tz_leave(v_old_tz);
      IF v_dlocked THEN
        DO RELEASE_LOCK(CONCAT('partman_data_', p_id));
      END IF;
      IF v_locked THEN
        DO RELEASE_LOCK('partman.maintenance');
      END IF;
      LEAVE proc;
    END IF;
    SET v_k = (p_i - v_i_last) DIV v_n + 1;
  END IF;

  IF v_k > v_maxrun AND NOT p_bulk THEN
    CALL _fail(CONCAT(v_k, ' partitions needed, more than max_partitions_per_run (', v_maxrun, '); nothing created'));
  END IF;
  IF (v_nparts + v_k) * COALESCE(v_sn, 1) > 8192 THEN
    CALL _fail(CONCAT('would exceed 8192 partitions (', v_nparts, ' + ', v_k, IF(v_sn IS NULL, '', CONCAT(', ', v_sn, ' subpartitions each')), '); nothing created'));
  END IF;

  -- Splitting pmax copies its rows: refuse when there are more than maintenance would repair.
  IF v_haspmax AND NOT p_bulk THEN
    SET @partman_rows = NULL;
    SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_rows FROM (SELECT 1 FROM ', v_fq,
                            ' PARTITION (pmax) LIMIT ', v_limit + 1, ') AS x');
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
    IF @partman_rows > v_limit THEN
      CALL _fail(CONCAT('pmax holds more than pmax_repair_max_rows (', v_limit, ') rows; drain it first'));
    END IF;
  END IF;

  -- At most 400 partitions per statement (keeps the statement text small); each one leaves pmax in place.
  SET v_done = 0;
  chunk: WHILE v_done < v_k DO
    SET v_j = v_done, v_list = '', v_batch = 0;
    WHILE v_j < v_k AND v_j < v_done + 400 DO
      IF p_kind = 'time' THEN
        SET v_t_lo = _time_add(v_t_last, v_j * v_n, v_unit),
            v_t_hi = _time_add(v_t_last, (v_j + 1) * v_n, v_unit);
        IF v_t_lo IS NULL OR v_t_hi IS NULL THEN
          CALL _fail('partition boundary is past the supported DATETIME range; nothing created');
        END IF;
        -- A step whose two ends give the same bound is zero-width (the hour skipped when clocks go forward
        -- in a TIMESTAMP zone): no partition is made for it
        -- Step j's upper bound is step j+1's lower bound: encode it once and reuse it (v_b_hi keeps its
        -- value from the previous step, also across chunks)
        IF v_j = 0 THEN
          CALL _encode_time(p_id, v_t_lo, v_b_lo);
        ELSE
          SET v_b_lo = v_b_hi;
        END IF;
        CALL _encode_time(p_id, v_t_hi, v_b_hi);
        IF v_b_lo IS NULL OR v_b_hi IS NULL THEN
          CALL _fail('time encoder returned NULL for a partition bound');
        END IF;
        IF v_b_lo <> v_b_hi THEN
          SET v_list = CONCAT(v_list, 'PARTITION ', _qi(_time_name(v_t_lo, v_unit, v_dts)), ' VALUES LESS THAN (',
                              v_b_hi, ')',
                              _part_place(_time_name(v_t_lo, v_unit, v_dts), v_sn, v_dd), ', ');
          SET v_batch = v_batch + 1;
        END IF;
      ELSE
        SET v_i_lo = v_i_last + v_j * v_n;
        SET v_list = CONCAT(v_list, 'PARTITION ', _qi(CONCAT('p', v_i_lo)),
                            IF(v_pm = 'list_columns', CONCAT(' VALUES IN (', v_i_lo, ')'),
                               CONCAT(' VALUES LESS THAN (', v_i_lo + v_n, ')')),
                            _part_place(CONCAT('p', v_i_lo), v_sn, v_dd), ', ');
        SET v_batch = v_batch + 1;
      END IF;
      SET v_j = v_j + 1;
    END WHILE;
    SET v_done = v_j;

    -- every step of this batch was zero-width: nothing to execute
    IF v_list = '' THEN
      ITERATE chunk;
    END IF;
    IF v_haspmax THEN
      SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' REORGANIZE PARTITION pmax INTO (', v_list,
                         'PARTITION pmax VALUES LESS THAN (MAXVALUE)', _part_place('pmax', v_sn, v_dd), ')');
    ELSE
      SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' ADD PARTITION (', LEFT(v_list, CHAR_LENGTH(v_list) - 2), ')');
    END IF;
    -- the check of _maintain_core: behind such a transaction the ALTER would queue, and every new query behind it
    IF v_trx > 0 AND NOT p_bulk THEN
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
        SET v_ok = FALSE,
            v_msg = CONCAT('session ', v_blk, ' holds a metadata lock on the table in a long transaction');
        LEAVE chunk;
      END IF;
    END IF;
    SET SESSION lock_wait_timeout = v_lwt;
    CALL _exec(p_id, 'create_partition', v_sql, FALSE, v_ok, v_msg);
    SET SESSION lock_wait_timeout = v_old_lwt;
    IF NOT v_ok THEN
      LEAVE chunk;
    END IF;
    SET v_made = v_made + v_batch;
  END WHILE;
  CALL _tz_leave(v_old_tz);
  IF v_dlocked THEN
    DO RELEASE_LOCK(CONCAT('partman_data_', p_id));
    SET v_dlocked = FALSE;
  END IF;
  IF v_locked THEN
    DO RELEASE_LOCK('partman.maintenance');
    SET v_locked = FALSE;
  END IF;
  IF NOT v_ok THEN
    CALL _fail(IF(v_made = 0, v_msg, CONCAT(v_made, ' partitions kept, call again to resume: ', v_msg)));
  END IF;
END$$

DELIMITER ;
