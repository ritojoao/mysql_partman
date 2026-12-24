DROP PROCEDURE IF EXISTS _maintain_core;

DELIMITER $$

-- Premake, pmax check, retention and analyze for one managed table.
-- Sets maintenance_last_run to NOW(), or to NULL when a step failed (not in a dry run).
-- A table that is skipped (long transaction holding a metadata lock) keeps its maintenance_last_run.
--   p_analyze  1/0 or NULL = follow analyze_new_partition, then the setting
CREATE PROCEDURE _maintain_core(IN p_id INT UNSIGNED, IN p_analyze TINYINT, IN p_dry_run BOOL)
proc: BEGIN
  DECLARE v_schema, v_table, v_col, v_rschema, v_last_name, v_part VARCHAR(64);
  DECLARE v_archive VARCHAR(200);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch VARCHAR(16);
  DECLARE v_ptype, v_unit, v_runit VARCHAR(8);
  DECLARE v_interval, v_retention VARCHAR(32);
  DECLARE v_premake, v_maxrun, v_lwt INT UNSIGNED;
  DECLARE v_keep, v_infinite, v_anp TINYINT;
  DECLARE v_analyze BOOL;
  DECLARE v_failed, v_rfail, v_decoded BOOL DEFAULT FALSE;
  DECLARE v_n, v_rn, v_k, v_nparts, v_pmax_rows, v_offset BIGINT;
  DECLARE v_fq, v_afq, v_qcol, v_msg, v_last_desc, v_prev_desc, v_drop TEXT;
  DECLARE v_list, v_sql LONGTEXT;
  DECLARE v_pmax_max VARCHAR(64);  -- MAX(control column) of the rows in pmax, as text
  DECLARE v_aschema, v_aname VARCHAR(64);
  DECLARE v_blk VARCHAR(80);
  DECLARE v_sess_tz VARCHAR(64);
  DECLARE v_idx TEXT;
  DECLARE v_pmax_limit BIGINT UNSIGNED;
  DECLARE v_trx INT UNSIGNED;
  DECLARE v_keepidx, v_haspmax TINYINT;
  DECLARE v_inst, v_cur BIGINT;
  DECLARE v_too_many, v_ok, v_blocked, v_created, v_aexists, v_arows, v_prows BOOL DEFAULT FALSE;
  DECLARE v_t_last, v_t_target, v_t_lo, v_t_hi, v_t_cut, v_t_ref DATETIME;
  DECLARE v_i_last, v_i_target, v_i_lo, v_i_max, v_i_cut BIGINT;
  DECLARE v_sn BIGINT;
  DECLARE v_b_lo, v_b_hi VARCHAR(40);
  DECLARE v_t_pmax DATETIME;

  DECLARE v_dd VARCHAR(255);
  DECLARE v_dts VARCHAR(32);
  DECLARE v_misnamed TEXT;

  SELECT table_schema, table_name, control_column, control_type, partition_type, partition_interval,
         partition_method, epoch, premake, retention, retention_keep_table, retention_schema, max_partitions_per_run, lock_wait_timeout,
         offset_id, infinite_time_partitions, analyze_new_partition,
         LEAST(pmax_repair_max_rows, 9223372036854775806), long_trx_threshold, retention_keep_index, has_pmax,
         sub_partitions, partition_data_directory, datetime_string
    INTO v_schema, v_table, v_col, v_ctype, v_ptype, v_interval,
         v_pm, v_epoch, v_premake, v_retention, v_keep, v_rschema, v_maxrun, v_lwt,
         v_offset, v_infinite, v_anp,
         v_pmax_limit, v_trx, v_keepidx, v_haspmax,
         v_sn, v_dd, v_dts
    FROM part_config WHERE id = p_id;
  SET v_lwt = LEAST(GREATEST(v_lwt, 1), 3600);
  -- analyze_new_partition outside 0/1 (a direct UPDATE) counts as not set: follow the setting
  SET v_analyze = COALESCE(p_analyze, IF(v_anp IN (0, 1), v_anp, NULL), _setting('analyze') = 'on');

  SET SESSION lock_wait_timeout = v_lwt;
  SET SESSION group_concat_max_len = 1048576;
  SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table)), v_qcol = _qi(v_col);
  CALL _parse_interval(v_ptype, v_interval, v_n, v_unit);

  -- Layout: ..., <last range partition>, pmax VALUES LESS THAN (MAXVALUE); without pmax (has_pmax = 0): ..., <last>
  -- With subpartitions information_schema has one row per subpartition: the filter keeps one row per partition.
  -- One read of information_schema for the whole layout: the rows go into a small session table, and the
  -- count, the last and the previous partition and the list_columns maximum come from that table. Each
  -- query on information_schema is a separate materialization that goes to the storage engine.
  -- Time tables make that one read through _decode_bounds (the layout is filled from _partition_decoded, and
  -- premake uses the same rows); id tables read information_schema directly.
  -- If decoding a bound raises (a bad bound, a failing user function), the layout is read directly and the
  -- error comes back at the premake step, after the layout checks have logged theirs.
  SET v_decoded = FALSE;
  IF v_ptype = 'time' THEN
    BEGIN
      DECLARE EXIT HANDLER FOR SQLEXCEPTION SET v_decoded = FALSE;
      CALL _decode_bounds(p_id, 0);
      SET v_decoded = TRUE;
    END;
  END IF;
  DROP TEMPORARY TABLE IF EXISTS _partition_layout;
  CREATE TEMPORARY TABLE _partition_layout (
    pos  INT NOT NULL PRIMARY KEY,
    name VARCHAR(64) CHARACTER SET utf8mb4 NOT NULL,
    descr TEXT NULL
  );
  IF v_decoded THEN
    INSERT INTO _partition_layout (pos, name, descr)
    SELECT pos, name, bound_desc FROM _partition_decoded;
  ELSE
    INSERT INTO _partition_layout (pos, name, descr)
    SELECT PARTITION_ORDINAL_POSITION, PARTITION_NAME, PARTITION_DESCRIPTION
      FROM information_schema.PARTITIONS
     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
       AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1);
  END IF;
  SET v_nparts = (SELECT COUNT(*) FROM _partition_layout);
  SET v_last_name = (SELECT name FROM _partition_layout ORDER BY pos DESC LIMIT 1);
  SET v_last_desc = (SELECT descr FROM _partition_layout ORDER BY pos DESC LIMIT 1);
  SET v_prev_desc = (SELECT descr FROM _partition_layout ORDER BY pos DESC LIMIT 1 OFFSET 1);
  IF NOT v_haspmax THEN
    -- the last partition holds the highest bound; a LIST layout is read by value, not by position
    -- (the table holds only this table's rows, so the CAST needs no guard here)
    SET v_prev_desc = IF(v_pm = 'list_columns',
                         (SELECT CAST(MAX(CAST(descr AS SIGNED)) AS CHAR) FROM _partition_layout),
                         v_last_desc);
  END IF;
  -- _partition_layout stays for the id analyze step below; every exit path drops it
  IF (v_haspmax AND (v_nparts < 2 OR v_last_name <> 'pmax' OR v_last_desc <> 'MAXVALUE'))
     OR (NOT v_haspmax AND (v_nparts < 1 OR v_last_desc = 'MAXVALUE')) THEN
    CALL _log(p_id, 'maintenance', 'error', NULL,
              IF(v_haspmax,
                 'unexpected layout: the last partition must be pmax VALUES LESS THAN (MAXVALUE), after at least one other',
                 'unexpected layout: the table has no partitions or its last partition is MAXVALUE, but it is configured without pmax (has_pmax = 0)'));
    DROP TEMPORARY TABLE _partition_layout;
    DROP TEMPORARY TABLE IF EXISTS _partition_decoded;
    IF NOT p_dry_run THEN
      UPDATE part_config SET maintenance_last_run = NULL WHERE id = p_id;
    END IF;
    LEAVE proc;
  END IF;
  -- A partition whose name differs from the name its lower bound gives (a hand made REORGANIZE) is reported once
  -- per run in one alert (not on a dry run); nothing is changed. The first partition has no known lower bound and is not checked.
  IF v_decoded AND v_ptype = 'time' AND NOT p_dry_run THEN
    SET v_misnamed = (SELECT GROUP_CONCAT(m.name ORDER BY m.pos SEPARATOR ', ')
                        FROM (SELECT d.pos, d.name, d.bound_desc,
                                     LAG(d.upper_t) OVER (ORDER BY d.pos) AS lower_t
                                FROM _partition_decoded AS d) AS m
                       WHERE m.lower_t IS NOT NULL AND m.bound_desc <> 'MAXVALUE'
                         AND m.name <> _time_name(m.lower_t, v_unit, v_dts));
    IF v_misnamed IS NOT NULL THEN
      CALL _log(p_id, 'maintenance', 'alert', NULL,
                CONCAT('partition name does not match its bound: ', LEFT(v_misnamed, 400)));
    END IF;
  END IF;

  -- A long transaction holding a metadata lock on the table would queue our ALTER behind it, and every
  -- new query on the table behind the ALTER. Skip the table. Without performance_schema, without the
  -- metadata instrument or without privilege on these tables the check finds nothing and is silent.
  IF v_trx > 0 THEN
    SET v_blk = NULL;
    -- INNODB_TRX.trx_started is in the system time zone of the server, SYSDATE() in the session's: compare both
    -- in the system zone (the session zone is the caller's or the table's)
    SET v_sess_tz = @@SESSION.time_zone;
    SET SESSION time_zone = 'SYSTEM';
    BEGIN
      DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET v_blk = NULL;
      -- SYSDATE() is the real clock; NOW() follows SET timestamp
      SET v_blk = (SELECT CONCAT(th.PROCESSLIST_ID, '|', TIMESTAMPDIFF(SECOND, trx.trx_started, SYSDATE()))
                     FROM performance_schema.metadata_locks AS ml
                     JOIN performance_schema.threads AS th ON th.THREAD_ID = ml.OWNER_THREAD_ID
                     JOIN information_schema.INNODB_TRX AS trx ON trx.trx_mysql_thread_id = th.PROCESSLIST_ID
                    WHERE ml.OBJECT_TYPE = 'TABLE' AND ml.LOCK_STATUS = 'GRANTED'
                      AND ml.OBJECT_SCHEMA = v_schema
                      AND ml.OBJECT_NAME = v_table
                      AND th.PROCESSLIST_ID <> CONNECTION_ID()
                      AND TIMESTAMPDIFF(SECOND, trx.trx_started, SYSDATE()) > v_trx
                    ORDER BY trx.trx_started
                    LIMIT 1);
    END;
    SET SESSION time_zone = v_sess_tz;
    IF v_blk IS NOT NULL THEN
      CALL _log(p_id, 'maintenance', 'skipped', NULL,
                CONCAT('table skipped: session ', SUBSTRING_INDEX(v_blk, '|', 1), ' holds a metadata lock on ', v_fq,
                       ' in a transaction open for ', SUBSTRING_INDEX(v_blk, '|', -1),
                       ' s (long_trx_threshold ', v_trx, ' s)'));
      DROP TEMPORARY TABLE _partition_layout;
      DROP TEMPORARY TABLE IF EXISTS _partition_decoded;
      LEAVE proc;
    END IF;
  END IF;

  -- Rows in pmax mean premake fell behind (or bad data). Count at most pmax_repair_max_rows + 1 of them.
  -- Up to the limit they are covered below; above it nothing is reorganized (that would copy them).
  -- A UUIDv7 column is read as hex text, HEX(MAX(...)): that is what _value_to_time takes.
  SET v_pmax_rows = 0, v_pmax_max = NULL;
  IF v_haspmax THEN
    SET @partman_rows = NULL, @partman_max = NULL;
    SET @partman_q = CONCAT('SELECT COUNT(*), ', IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), 'HEX(MAX(c))', 'MAX(c)'),
                            ' INTO @partman_rows, @partman_max FROM (SELECT ', v_qcol,
                            ' AS c FROM ', v_fq, ' PARTITION (pmax) LIMIT ', v_pmax_limit + 1, ') AS x');
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
    SET v_pmax_rows = @partman_rows, v_pmax_max = IF(@partman_rows > 0, @partman_max, NULL);
  END IF;
  IF v_pmax_rows > v_pmax_limit THEN
    SET v_blocked = TRUE;
    CALL _log(p_id, 'check_pmax', 'alert', NULL,
              CONCAT('more than ', v_pmax_limit, ' row(s) in pmax (pmax_repair_max_rows); pmax is not reorganized ',
                     'and no partitions are added until it is drained'));
  ELSEIF v_pmax_rows > 0 THEN
    CALL _log(p_id, 'check_pmax', 'alert', NULL,
              CONCAT(v_pmax_rows, ' row(s) in pmax, max ', v_col, ' = ', v_pmax_max,
                     '; new partitions will be added to cover them'));
  END IF;

  -- Premake: split pmax into the missing partitions.
  SET v_k = 0, v_list = '';
  IF v_ptype = 'time' THEN
    -- the last bound before pmax (the last partition without pmax), from the decoded bounds (decoded above
    -- with the layout; the layout has not changed since, so only a failed decode is repeated, to raise its error)
    IF NOT v_decoded THEN
      CALL _decode_bounds(p_id, 0);
    END IF;
    SET v_t_last = (SELECT upper_t FROM _partition_decoded WHERE pos = v_nparts - IF(v_haspmax, 1, 0));
    IF v_infinite THEN
      SET v_t_ref = _time_now(v_pm);
    ELSE
      -- Premake from the newest row; an empty table gets nothing new.
      SET @partman_max = NULL;
      SET @partman_q = CONCAT('SELECT ', IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), 'HEX(MAX(', 'MAX('), v_qcol,
                              IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), '))', ')'), ' INTO @partman_max FROM ', v_fq);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      -- A text value that does not parse raises 1411 in strict mode and is NULL otherwise: the clock decides then
      BEGIN
        DECLARE CONTINUE HANDLER FOR 1411 SET v_t_ref = NULL;
        CALL _decode_value(p_id, CAST(@partman_max AS CHAR), v_t_ref);
      END;
      IF v_t_ref IS NULL AND @partman_max IS NOT NULL THEN
        CALL _log(p_id, 'premake', 'alert', NULL,
                  CONCAT('MAX(', v_col, ') = ', LEFT(CAST(@partman_max AS CHAR), 64), ' does not parse; premake follows the clock'));
        SET v_t_ref = _time_now(v_pm);
      END IF;
    END IF;
    IF v_t_ref IS NULL THEN
      SET v_t_target = v_t_last;
    ELSE
      SET v_t_target = _time_add(_time_floor(v_t_ref, v_n, v_unit), (v_premake + 1) * v_n, v_unit);
      -- NULL = past DATETIME: raise instead of ending the loop silently (_run_maintenance logs it as an error)
      IF v_t_target IS NULL THEN
        CALL _fail('partition boundary is past the supported DATETIME range');
      END IF;
    END IF;
    IF v_pmax_max IS NOT NULL THEN
      BEGIN
        DECLARE CONTINUE HANDLER FOR 1411 SET v_t_pmax = NULL;
        CALL _decode_value(p_id, v_pmax_max, v_t_pmax);
      END;
    END IF;
    grow: LOOP
      SET v_t_lo = _time_add(v_t_last, v_k * v_n, v_unit);
      IF NOT (v_t_lo < v_t_target OR (v_t_pmax IS NOT NULL AND v_t_lo <= v_t_pmax)) THEN
        LEAVE grow;
      END IF;
      IF v_k >= v_maxrun THEN
        SET v_too_many = TRUE;
        LEAVE grow;
      END IF;
      SET v_t_hi = _time_add(v_t_last, (v_k + 1) * v_n, v_unit);
      IF v_t_hi IS NULL THEN
        CALL _fail('partition boundary is past the supported DATETIME range');
      END IF;
      -- A step whose two ends give the same bound is zero-width (the hour skipped when clocks go forward
      -- in a TIMESTAMP zone): no partition is made for it
      -- Step k's upper bound is step k+1's lower bound: encode it once and reuse it (v_b_hi keeps its value
      -- from the previous step even when that step was zero-width)
      IF v_k = 0 THEN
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
      END IF;
      SET v_k = v_k + 1;
    END LOOP;
  ELSE
    -- LIST COLUMNS: one value per partition, the next one is the highest value + 1
    SET v_i_last = CAST(v_prev_desc AS SIGNED) + IF(v_pm = 'list_columns', 1, 0);
    SET @partman_max = NULL;
    SET @partman_q = CONCAT('SELECT MAX(', v_qcol, ') INTO @partman_max FROM ', v_fq);
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
    SET v_i_max = @partman_max;
    SET v_i_target = v_offset + (FLOOR((COALESCE(v_i_max, 0) - v_offset) / v_n) + 1 + v_premake) * v_n;
    grow: LOOP
      SET v_i_lo = v_i_last + v_k * v_n;
      IF v_i_lo >= v_i_target THEN
        LEAVE grow;
      END IF;
      IF v_k >= v_maxrun THEN
        SET v_too_many = TRUE;
        LEAVE grow;
      END IF;
      SET v_list = CONCAT(v_list, 'PARTITION ', _qi(CONCAT('p', v_i_lo)),
                          IF(v_pm = 'list_columns', CONCAT(' VALUES IN (', v_i_lo, ')'),
                             CONCAT(' VALUES LESS THAN (', v_i_lo + v_n, ')')),
                          _part_place(CONCAT('p', v_i_lo), v_sn, v_dd), ', ');
      SET v_k = v_k + 1;
    END LOOP;
  END IF;

  IF v_blocked THEN
    SET v_k = 0;
  ELSEIF v_too_many THEN
    CALL _log(p_id, 'premake', 'alert', NULL,
              CONCAT('more than max_partitions_per_run (', v_maxrun, ') partitions needed; nothing created. ',
                     'Check pmax for bad rows or raise the limit.'));
  ELSEIF (v_nparts + v_k) * COALESCE(v_sn, 1) > 8192 THEN
    CALL _log(p_id, 'premake', 'alert', NULL,
              CONCAT('would exceed 8192 partitions (', v_nparts, ' + ', v_k, IF(v_sn IS NULL, '', CONCAT(', ', v_sn, ' subpartitions each')),
                     '); nothing created: set retention or drop old partitions'));
  ELSEIF v_k > 0 AND v_list <> '' THEN
    IF v_haspmax THEN
      SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' REORGANIZE PARTITION pmax INTO (', v_list,
                         'PARTITION pmax VALUES LESS THAN (MAXVALUE)', _part_place('pmax', v_sn, v_dd), ')');
    ELSE
      -- no pmax: the new partitions are appended (v_list ends with ', ')
      SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' ADD PARTITION (', LEFT(v_list, CHAR_LENGTH(v_list) - 2), ')');
    END IF;
    CALL _exec(p_id, 'premake', v_sql, p_dry_run, v_ok, v_msg);
    IF NOT v_ok THEN
      SET v_failed = TRUE;
    ELSE
      SET v_created = TRUE;
    END IF;
  END IF;

  -- ANALYZE the partition that has just stopped being current: the one before the partition holding
  -- NOW() (time) or MAX(control) (id). Only when partitions were added, i.e. when a new period began.
  IF v_created AND v_analyze THEN
    SET v_cur = NULL, v_aname = NULL;
    IF v_ptype = 'time' THEN
      IF v_t_ref IS NOT NULL THEN
        -- premake changed the layout: decode again. A dry run changes nothing, so the decoded rows stay valid
        IF NOT p_dry_run THEN
          CALL _decode_bounds(p_id, 0);
        END IF;
        SET v_cur = (SELECT MIN(pos) FROM _partition_decoded WHERE bound_desc <> 'MAXVALUE' AND upper_t > v_t_ref);
      END IF;
    ELSEIF v_i_max IS NOT NULL AND v_pm = 'list_columns' THEN
      -- a LIST bound is the value stored, not an upper bound: the previous partition is the highest value below
      -- MAX(control), whatever its position
      SET v_aname = (SELECT name FROM _partition_layout WHERE CAST(descr AS SIGNED) < v_i_max
                      ORDER BY CAST(descr AS SIGNED) DESC LIMIT 1);
    ELSEIF v_i_max IS NOT NULL THEN
      -- from the layout read above (before premake); the table holds only this table's rows, so no CASE guard
      SET v_cur = (SELECT MIN(pos) FROM _partition_layout
                    WHERE descr <> 'MAXVALUE' AND CAST(descr AS SIGNED) > v_i_max);
    END IF;
    IF v_cur > 1 AND v_ptype <> 'time' THEN
      SET v_aname = (SELECT name FROM _partition_layout WHERE pos = v_cur - 1);
    ELSEIF v_cur > 1 THEN
      SET v_aname = (SELECT name FROM _partition_decoded WHERE pos = v_cur - 1);
    END IF;
    IF v_aname IS NOT NULL THEN
      CALL _exec(p_id, 'analyze', CONCAT('ALTER TABLE ', v_fq, ' ANALYZE PARTITION ', _qi(v_aname)),
                 p_dry_run, v_ok, v_msg);
      IF NOT v_ok THEN
        SET v_failed = TRUE;
      END IF;
    END IF;
  END IF;

  DROP TEMPORARY TABLE IF EXISTS _partition_layout;

  -- Retention: expired partitions, never the last one before pmax.
  -- Id tables measure retention from MAX(control column). When premake has just refused that same value as
  -- too far ahead, it may be a bad row: nothing is removed on its account.
  IF v_retention IS NOT NULL AND v_retention <> '' AND v_too_many AND v_ptype <> 'time' THEN
    CALL _log(p_id, 'retention', 'alert', NULL,
              CONCAT('skipped: MAX(', v_col, ') = ', v_i_max, ' is more than max_partitions_per_run (', v_maxrun,
                     ') partitions ahead and retention is measured from it. Check pmax for bad rows or raise the limit.'));
  ELSEIF v_retention IS NOT NULL AND v_retention <> '' THEN
    CALL _retention_apply(p_id, v_retention, v_keep, v_rschema, v_keepidx, v_i_max, NULL, p_dry_run,
                      v_ptype = 'time' AND (NOT v_created OR p_dry_run), v_rfail);
    IF v_rfail THEN
      SET v_failed = TRUE;
    END IF;
  END IF;

  IF NOT p_dry_run THEN
    UPDATE part_config SET maintenance_last_run = IF(v_failed, NULL,
        IF(@partman_orig_tz IS NULL, NOW(), COALESCE(CONVERT_TZ(NOW(), @@SESSION.time_zone, @partman_orig_tz), NOW())))
     WHERE id = p_id;
  END IF;
END$$

DELIMITER ;
