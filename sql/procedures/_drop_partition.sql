DROP PROCEDURE IF EXISTS _drop_partition;

DELIMITER $$

-- Behind drop_partition_time, drop_partition_id and drop_partition: apply retention once, with the given values, the
-- way maintenance does (same code, _retention_apply). part_config is not changed. A NULL argument
-- means the configured value (p_keep_index: the retention_keep_index column; p_reference, time tables only:
-- the time "now" stands for in the cut-off, NULL = the current time). Raises an error when no retention is configured or given, or when a
-- statement fails (it is in part_log). A real run holds GET_LOCK('partman.maintenance') like the scheduled
-- run does (waiting up to the table's lock_wait_timeout, then raising an error), so the two never work on
-- the same partitions at once; a dry run changes nothing and takes no lock. A real run also takes
-- GET_LOCK('partman_data_<id>', 0) and, like a dry run, refuses a table where partition_data_proc or
-- undo_partition_proc is unfinished. The session lock_wait_timeout,
-- group_concat_max_len and time zone are restored also when a statement fails.
-- Refused before any statement, as maintenance does: an id table whose MAX(control column) is more than
-- max_partitions_per_run partitions ahead (also on a dry run), and, on a real run, a transaction open longer than
-- long_trx_threshold that holds a metadata lock on the table. A retention alert (INSTANT columns) is an error too.
-- Result set and partman.partman_result, one row per statement:
--   action, statement, message   (message is NULL; a dry run only logs and returns the statements)
CREATE PROCEDURE _drop_partition(IN p_table VARCHAR(261), IN p_kind VARCHAR(8), IN p_retention VARCHAR(32),
                                 IN p_keep_table TINYINT, IN p_retention_schema VARCHAR(64), IN p_dry_run BOOL,
                                 IN p_keep_index TINYINT, IN p_reference DATETIME)
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_schema, v_table, v_col, v_cschema, v_rschema VARCHAR(64);
  DECLARE v_ptype, v_unit VARCHAR(8);
  DECLARE v_retention VARCHAR(32);
  DECLARE v_keep, v_keepidx TINYINT;
  DECLARE v_lwt INT UNSIGNED;
  DECLARE v_n, v_i_max, v_base BIGINT;
  DECLARE v_sn BIGINT;
  DECLARE v_pm VARCHAR(32);
  DECLARE v_haspmax TINYINT;
  DECLARE v_offset, v_interval_n, v_maxrun, v_premake, v_i_last, v_i_target BIGINT;
  DECLARE v_interval VARCHAR(32);
  DECLARE v_iunit VARCHAR(8);
  DECLARE v_trx INT UNSIGNED;
  DECLARE v_blk VARCHAR(80);
  DECLARE v_alert BOOL DEFAULT FALSE;
  DECLARE v_failed BOOL DEFAULT FALSE;
  DECLARE v_msg TEXT;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;
  DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
  DECLARE v_locked BOOL DEFAULT FALSE;
  DECLARE v_dlocked BOOL DEFAULT FALSE;
  DECLARE v_pd, v_undo TINYINT;
  DECLARE v_dry BOOL DEFAULT COALESCE(p_dry_run, FALSE);
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF v_dlocked THEN
      DO RELEASE_LOCK(CONCAT('partman_data_', v_id));
    END IF;
    IF v_locked THEN
      DO RELEASE_LOCK('partman.maintenance');
    END IF;
    SET SESSION group_concat_max_len = v_old_gcml, SESSION lock_wait_timeout = v_old_lwt;
    CALL _tz_leave(v_old_tz);
    RESIGNAL;
  END;

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  SELECT table_schema, table_name, control_column, partition_type, retention, retention_keep_table,
         retention_keep_index, retention_schema, lock_wait_timeout, sub_partitions,
         partition_method, has_pmax, offset_id, partition_interval, max_partitions_per_run, premake,
         long_trx_threshold
    INTO v_schema, v_table, v_col, v_ptype, v_retention, v_keep, v_keepidx, v_cschema, v_lwt, v_sn,
         v_pm, v_haspmax, v_offset, v_interval, v_maxrun, v_premake, v_trx
    FROM part_config WHERE id = v_id;
  SET v_lwt = LEAST(GREATEST(v_lwt, 1), 3600);
  IF v_ptype <> p_kind THEN
    CALL _fail(CONCAT('table is partitioned by ', v_ptype, ', use drop_partition_', v_ptype));
  END IF;
  SET v_retention = COALESCE(NULLIF(TRIM(p_retention), ''), NULLIF(v_retention, ''));
  IF v_retention IS NULL THEN
    CALL _fail('no retention: pass p_retention or configure one');
  END IF;
  CALL _parse_interval(v_ptype, v_retention, v_n, v_unit);
  IF p_keep_table IS NOT NULL AND p_keep_table NOT IN (0, 1) THEN
    CALL _fail('p_keep_table must be 0, 1 or NULL');
  END IF;
  IF p_keep_index IS NOT NULL AND p_keep_index NOT IN (0, 1) THEN
    CALL _fail('p_keep_index must be 0, 1 or NULL');
  END IF;
  SET v_keep = COALESCE(p_keep_table, v_keep), v_keepidx = COALESCE(p_keep_index, v_keepidx),
      v_rschema = COALESCE(NULLIF(p_retention_schema, ''), v_cschema);
  IF v_keep = 1 AND v_sn IS NOT NULL THEN
    CALL _fail('p_keep_table needs EXCHANGE, which MySQL refuses on subpartitions; pass 0');
  END IF;
  IF v_keep = 1 AND v_rschema IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = v_rschema) THEN
    CALL _fail(CONCAT('schema does not exist: ', v_rschema));
  END IF;

  SET @partman_run_id = NULL;
  IF NOT v_dry THEN
    IF COALESCE(GET_LOCK('partman.maintenance', v_lwt), 0) <> 1 THEN
      CALL _fail('a maintenance run or another manual drop holds the lock partman.maintenance; try again later');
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
  IF v_ptype = 'id' THEN
    SET @partman_rows = NULL;
    SET @partman_q = CONCAT('SELECT MAX(', _qi(v_col), ') INTO @partman_rows FROM ',
                            _qi(v_schema), '.', _qi(v_table));
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
    SET v_i_max = @partman_rows;
    -- the bad-row test of _maintain_core: retention is measured from MAX(control column), so a value that
    -- premake would refuse as too far ahead must not expire anything
    CALL _parse_interval(v_ptype, v_interval, v_interval_n, v_iunit);
    SET v_i_last = (SELECT MAX(CASE WHEN TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                                     AND PARTITION_DESCRIPTION <> 'MAXVALUE'
                                    THEN CAST(PARTITION_DESCRIPTION AS SIGNED) END)
                      FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table) + IF(v_pm = 'list_columns', 1, 0);
    SET v_i_target = v_offset + (FLOOR((v_i_max - v_offset) / v_interval_n) + 1 + v_premake) * v_interval_n;
    IF v_i_target > v_i_last + v_maxrun * v_interval_n THEN
      CALL _fail(CONCAT('retention failed: MAX(', v_col, ') is over max_partitions_per_run partitions ahead; ',
                        'check pmax for bad rows or raise the limit'));
    END IF;
  END IF;
  -- the long transaction check of _maintain_core: our ALTER would queue behind it, and every new query behind
  -- the ALTER. Without performance_schema or the privilege on these tables it finds nothing.
  IF NOT v_dry AND v_trx > 0 THEN
    BEGIN
      DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET v_blk = NULL;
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
    IF v_blk IS NOT NULL THEN
      CALL _fail(CONCAT('retention failed: session ', SUBSTRING_INDEX(v_blk, '|', 1), ' holds a metadata lock on ',
                        v_schema, '.', v_table, ' in a transaction open for ', SUBSTRING_INDEX(v_blk, '|', -1), ' s'));
    END IF;
  END IF;
  SET v_base = COALESCE((SELECT MAX(id) FROM part_log), 0);

  SET SESSION lock_wait_timeout = v_lwt;
  SET SESSION group_concat_max_len = 1048576;
  -- the cut and the bounds are in the time zone of the table
  CALL _tz_enter(v_id);
  CALL _retention_apply(v_id, v_retention, v_keep, v_rschema, v_keepidx, v_i_max, p_reference, v_dry, 0, v_failed);
  CALL _tz_leave(v_old_tz);
  SET SESSION group_concat_max_len = v_old_gcml;
  SET SESSION lock_wait_timeout = v_old_lwt;
  IF v_dlocked THEN
    DO RELEASE_LOCK(CONCAT('partman_data_', v_id));
    SET v_dlocked = FALSE;
  END IF;
  IF v_locked THEN
    DO RELEASE_LOCK('partman.maintenance');
    SET v_locked = FALSE;
  END IF;

  -- the invisible key is for sql_require_primary_key; the versioned comments keep servers without INVISIBLE
  -- (MySQL before 8.0.23) able to create the routine
  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    action    VARCHAR(32) NOT NULL,
    statement LONGTEXT NULL,
    message   TEXT NULL,
    rn        BIGINT NOT NULL AUTO_INCREMENT /*!80023 INVISIBLE */ /*M!100303 INVISIBLE */ PRIMARY KEY
  );
  -- only the rows of this call: run_id is NULL outside a maintenance run, and a dry run takes no lock, so
  -- others log under the same table while it runs
  INSERT INTO partman_result (action, statement, message)
  SELECT action, statement, message FROM part_log
   WHERE id > v_base AND config_id = v_id AND run_id IS NULL AND action = 'retention'
     AND status = IF(v_dry, 'dry_run', 'ok') ORDER BY id;
  SET v_alert = EXISTS (SELECT 1 FROM part_log WHERE id > v_base AND config_id = v_id AND run_id IS NULL
                           AND action = 'retention' AND status = 'alert');
  SET v_msg = (SELECT message FROM part_log WHERE id > v_base AND config_id = v_id AND run_id IS NULL
                  AND action = 'retention' AND status = 'error' ORDER BY id LIMIT 1);
  IF v_failed THEN
    CALL _fail(CONCAT('retention failed: ', COALESCE(v_msg, 'see part_log')));
  END IF;
  -- the only retention alert: INSTANT columns block EXCHANGE, nothing was done
  IF v_alert THEN
    CALL _fail('retention failed: INSTANT columns block EXCHANGE; rebuild the table or keep_table 0 (see part_log)');
  END IF;
  IF v_dry THEN
    CALL _emit_result(NULL);
  END IF;
END$$

DELIMITER ;
