DROP PROCEDURE IF EXISTS partition_data_proc;

DELIMITER $$

-- Move rows into a managed table in batches, one transaction per batch. Explicit and blocking for the caller;
-- never started by maintenance.
--   p_table         the managed table (schema.table)
--   p_source_table  a table with the same columns and a primary key: its rows are copied (or, with
--                   delete_source, moved) into p_table in primary key order, after creating the partitions each
--                   batch needs, so no row ever lands in pmax.
--                   NULL: drain pmax, by method (option method below), until pmax is empty.
--   p_options JSON  batch_size (10000), batches (NULL = until done), sleep (0 seconds between batches),
--                   delete_source (false; needs a source table), lock_wait_timeout (the table's setting),
--                   order ('ASC' = by increasing primary key, the default; 'DESC' = by decreasing primary key, so
--                   the rows with the highest keys, normally the newest, move first; case-insensitive; DESC needs
--                   a source table, as a pmax drain can only create partitions upwards)
--                   Options of the pmax drain only (no source table):
--                   method ('reorganize' = the default: REORGANIZE slices that create the partitions for the rows
--                   waiting in pmax, batch_size rows, at least, per slice; each slice blocks writes to the table
--                   while it runs, and every row stays visible. 'stage' = batches with row locks only: phase out
--                   moves the rows of pmax, batch_size per transaction, into a staging table; phase in copies them
--                   back after creating the partitions they need, so pmax is nearly empty when it is split.
--                   Needs a primary key like a source table. Staged rows are not visible in the table between the
--                   two phases. Triggers of the table fire for every staged row and every row copied back),
--                   stage_table (bare name of the staging table, in the schema of the managed table; default
--                   <table>_pmax_stage cut to 64 characters; it must not exist when the drain starts, and it is
--                   dropped when the drain finishes), allow_triggers (false; stage refuses a table that has
--                   triggers unless true). stage_table and allow_triggers need method stage.
--                   analyze (false; true runs ANALYZE TABLE on the managed table once, when the run has finished:
--                   not when it stopped by batches and not after an error; a failed ANALYZE is logged as analyze
--                   error and does not fail the run. pg_partman's p_analyze defaults to true; here the default
--                   stays false so that existing calls do not change)
--                   batch_interval (false; needs a source table, not with method stage and not with batch_size, which it
--                   replaces: true makes one batch of all the source rows whose control value falls into ONE partition
--                   of the managed table, so a batch is one partition interval, not batch_size rows; pg_partman's
--                   p_batch_interval. Intervals go from the oldest or lowest value up, or with order DESC from the
--                   newest or highest down; an interval without rows is skipped and is no batch, so batches counts
--                   non-empty intervals. The control column must be DATE, DATETIME or TIMESTAMP, or the table must be
--                   partitioned by id. Rows whose control value is NULL are not moved. The position records the next
--                   interval, so a run resumes only with the same option)
--                   ignored_columns (NULL = none; a JSON array of column names, needs a source table: these columns are not copied,
--                   so the managed table's column takes its default, and they may exist on only one of the two tables. Refused: a
--                   name found on neither table, the control column and any primary key column. pg_partman's p_ignored_columns)
--                   max_threads_running (NULL = off; a positive integer: before each batch the server status Threads_running is
--                   read, and while it is greater than the value the run sleeps 1 second and reads it again),
--                   max_history_length (NULL = off; the same on the InnoDB history list length, metric trx_rseg_history_len;
--                   a value that cannot be read counts as not exceeded),
--                   max_applier_queue (NULL = off; the same on the largest Group Replication applier queue,
--                   COUNT_TRANSACTIONS_REMOTE_IN_APPLIER_QUEUE of performance_schema.replication_group_member_stats; MySQL
--                   only: on MariaDB, or without Group Replication, it counts as not exceeded),
--                   max_wait (60 seconds; 0 or more: the longest one pause may last. When the load is still over a limit after
--                   that long, the run stops before moving the batch, as when batches is reached, and logs
--                   'paused: <status> <value> > <limit> for <n> s, run stopped'; run it again to resume)
-- Whatever limits are given, the external throttle flag (partman.throttle_set, table part_throttle) is read before
-- each batch: while it is on the run pauses like for a limit, with the same max_wait, and logs
-- 'paused: throttled: <reason> for <n> s, run stopped'. Without max_wait the 60 seconds apply here too.
-- The position is stored in part_config.partition_data_position and partition_data_in_progress stays 1 until
-- the run finishes, also after an error or a stop by batches: run it again with the same arguments (the same
-- order, method and batch_interval too) to resume. A stage drain resumes in the phase it stopped in, with the staging table it
-- recorded; batches counts the batches of both phases.
-- Scheduled maintenance skips the table meanwhile. A batch that fails is rolled back whole. Logged as
-- partition_data. One run per table at a time (GET_LOCK partman_data_<id>, not waited for). Needs a primary key
-- on the source (on the table itself for method stage), without binary, blob, float, double, bit, json, enum,
-- set or geometry columns in it.
CREATE PROCEDURE partition_data_proc(IN p_table VARCHAR(261), IN p_source_table VARCHAR(261), IN p_options JSON)
pdp: BEGIN
  DECLARE v_id INT UNSIGNED;
  DECLARE v_schema, v_table, v_col, v_src_schema, v_src_table VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch VARCHAR(16);
  DECLARE v_ptype VARCHAR(8);
  DECLARE v_mode VARCHAR(8);
  DECLARE v_order VARCHAR(4) DEFAULT 'ASC';
  DECLARE v_oval JSON;
  DECLARE v_srcname VARCHAR(130);
  DECLARE v_lock VARCHAR(64);
  DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_haspmax, v_pd, v_undo, v_delete, v_analyze TINYINT;
  DECLARE v_lwt, v_size, v_max_batches, v_sleep, v_opt_lwt, v_rows, v_total, v_batches BIGINT;
  DECLARE v_fq, v_src_fq, v_cols, v_pk, v_pkd, v_arr, v_where, v_ctrl_expr, v_qcol, v_errmsg TEXT;
  DECLARE v_isnum VARCHAR(64);
  DECLARE v_npk INT;
  DECLARE v_pos, v_lower, v_upper JSON;
  DECLARE v_cmax, v_prev VARCHAR(64);
  DECLARE v_cmax_t DATETIME;
  DECLARE v_in_txn, v_started, v_finished BOOL DEFAULT FALSE;
  DECLARE v_resume, v_method_given, v_exists, v_ok, v_from_start, v_out_done BOOL DEFAULT FALSE;
  DECLARE v_method VARCHAR(12) DEFAULT 'reorganize';
  DECLARE v_stored_method VARCHAR(12);
  DECLARE v_phase VARCHAR(16) DEFAULT 'out';
  DECLARE v_stage_name, v_stored_name VARCHAR(64);
  DECLARE v_stage_full VARCHAR(130);
  DECLARE v_stage_fq, v_pmax_from, v_msg TEXT;
  DECLARE v_mval, v_sval JSON;
  DECLARE v_allow_trg TINYINT;
  DECLARE v_rows_in BIGINT;
  DECLARE v_ivl TINYINT;
  DECLARE v_iend BOOL DEFAULT FALSE;
  DECLARE v_inext, v_icur, v_ilo, v_ihi, v_pname, v_newnext VARCHAR(64);
  DECLARE v_nlit TEXT;
  DECLARE v_vt DATETIME;
  DECLARE v_vi BIGINT;
  DECLARE v_max_thr, v_max_hist, v_max_app, v_max_wait BIGINT;
  DECLARE v_pause VARCHAR(255);
  DECLARE v_ign, v_ig_name TEXT;
  DECLARE v_ig_arr JSON;
  DECLARE v_ig_i INT;
  DECLARE v_errno INT;
  DECLARE v_dry, v_skip BOOL DEFAULT FALSE;
  DECLARE v_wh_run TEXT;
  DECLARE v_pmax_rows BIGINT;
  -- information_schema_stats_expiry is MySQL only; NULL = not changed, nothing to restore
  DECLARE v_old_exp BIGINT DEFAULT NULL;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_errmsg = MESSAGE_TEXT;
    IF v_errmsg NOT LIKE 'partman: %' THEN
      SET v_errmsg = CONCAT('errno ', v_errno, ': ', v_errmsg);
    END IF;
    IF v_in_txn THEN
      ROLLBACK AND NO CHAIN NO RELEASE;
    END IF;
    CALL _tz_leave(v_old_tz);
    IF v_old_exp IS NOT NULL THEN
      SET @partman_q = CONCAT('SET SESSION information_schema_stats_expiry = ', v_old_exp);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
    END IF;
    IF v_started THEN
      -- A run that fails before it moved anything leaves no marker: scheduled maintenance would skip the table for
      -- a copy that never began. After progress the marker and the position stay, and the next call resumes.
      -- The staging table this call created goes with the marker, if it is empty, or every rerun would be refused.
      BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
        UPDATE part_config SET partition_data_in_progress = 0, partition_data_position = NULL
         WHERE id = v_id AND partition_data_position IS NOT NULL
           AND COALESCE(CAST(JSON_EXTRACT(partition_data_position, '$.rows') AS SIGNED), 0) = 0
           AND COALESCE(CAST(JSON_EXTRACT(partition_data_position, '$.rows_in') AS SIGNED), 0) = 0
           AND COALESCE(CAST(JSON_EXTRACT(partition_data_position, '$.slices') AS SIGNED), 0) = 0;
        IF ROW_COUNT() > 0 AND v_method = 'stage' AND NOT v_resume THEN
          SET @partman_k = 1;
          SET @partman_q = CONCAT('SELECT EXISTS (SELECT 1 FROM ', v_stage_fq, ') INTO @partman_k');
          PREPARE partman_q FROM @partman_q;
          EXECUTE partman_q;
          DEALLOCATE PREPARE partman_q;
          IF @partman_k = 0 THEN
            CALL _exec(v_id, 'partition_data', CONCAT('DROP TABLE ', v_stage_fq), FALSE, v_ok, v_msg);
          END IF;
        END IF;
      END;
      CALL _log(v_id, 'partition_data', 'error', NULL, v_errmsg);
    END IF;
    SET SESSION lock_wait_timeout = v_old_lwt;
    IF v_lock IS NOT NULL THEN
      DO RELEASE_LOCK(v_lock);
    END IF;
    IF v_errmsg LIKE 'partman: %' THEN
      RESIGNAL;
    ELSE
      CALL _fail(CONCAT('batch failed, rolled back: ', v_errmsg));
    END IF;
  END;

  SET @partman_run_id = NULL;
  SET v_id = _config_id(p_table);
  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  CALL _option_keys(p_options, 'batch_size,batches,sleep,delete_source,lock_wait_timeout,order,method,stage_table,allow_triggers,analyze,batch_interval,ignored_columns,max_threads_running,max_history_length,max_applier_queue,max_wait,dry_run');
  CALL _option_int(p_options, 'batch_size', 10000, 1, 10000000, FALSE, v_size);
  CALL _option_int(p_options, 'batches', NULL, 1, 2147483647, TRUE, v_max_batches);
  CALL _option_int(p_options, 'sleep', 0, 0, 3600, FALSE, v_sleep);
  CALL _option_int(p_options, 'lock_wait_timeout', NULL, 1, 3600, TRUE, v_opt_lwt);
  CALL _option_bool(p_options, 'delete_source', 0, FALSE, v_delete);
  CALL _option_bool(p_options, 'analyze', 0, FALSE, v_analyze);
  CALL _option_bool(p_options, 'dry_run', 0, FALSE, v_dry);
  CALL _option_bool(p_options, 'batch_interval', 0, FALSE, v_ivl);
  CALL _option_int(p_options, 'max_threads_running', NULL, 1, 2147483647, TRUE, v_max_thr);
  CALL _option_int(p_options, 'max_history_length', NULL, 1, 2147483647, TRUE, v_max_hist);
  CALL _option_int(p_options, 'max_applier_queue', NULL, 1, 2147483647, TRUE, v_max_app);
  CALL _option_int(p_options, 'max_wait', 60, 0, 86400, FALSE, v_max_wait);
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.ignored_columns') THEN
    SET v_ig_arr = JSON_EXTRACT(p_options, '$.ignored_columns');
    IF JSON_TYPE(v_ig_arr) = 'ARRAY' THEN
      SET v_ig_i = 0;
      WHILE v_ig_i < JSON_LENGTH(v_ig_arr) DO
        IF JSON_TYPE(JSON_EXTRACT(v_ig_arr, CONCAT('$[', v_ig_i, ']'))) <> 'STRING' THEN
          CALL _fail('option ignored_columns must be a JSON array of column names');
        END IF;
        SET v_ig_name = JSON_UNQUOTE(JSON_EXTRACT(v_ig_arr, CONCAT('$[', v_ig_i, ']')));
        IF v_ig_name = '' OR LOCATE(',', v_ig_name) > 0 OR CHAR_LENGTH(v_ig_name) > 64 THEN
          CALL _fail(CONCAT('invalid ignored column name: ', LEFT(v_ig_name, 40)));
        END IF;
        SET v_ign = CONCAT_WS(',', v_ign, v_ig_name), v_ig_i = v_ig_i + 1;
      END WHILE;
    ELSEIF JSON_TYPE(v_ig_arr) <> 'NULL' THEN
      CALL _fail('option ignored_columns must be a JSON array of column names');
    END IF;
  END IF;
  IF p_source_table IS NULL AND v_ign IS NOT NULL THEN
    CALL _fail('option ignored_columns needs a source table');
  END IF;
  IF p_source_table IS NULL AND v_delete THEN
    CALL _fail('option delete_source needs a source table');
  END IF;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.order') THEN
    SET v_oval = JSON_EXTRACT(p_options, '$.order');
    IF JSON_TYPE(v_oval) = 'STRING' AND LOWER(JSON_UNQUOTE(v_oval)) IN ('asc', 'desc') THEN
      SET v_order = UPPER(JSON_UNQUOTE(v_oval));
    ELSEIF JSON_TYPE(v_oval) <> 'NULL' THEN
      CALL _fail('option order must be ''ASC'' or ''DESC''');
    END IF;
  END IF;
  IF p_source_table IS NULL AND v_order = 'DESC' THEN
    CALL _fail('option order DESC needs a source table: pmax is drained from the oldest value, partitions are created upwards');
  END IF;
  CALL _option_bool(p_options, 'allow_triggers', 0, FALSE, v_allow_trg);
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.method') THEN
    SET v_mval = JSON_EXTRACT(p_options, '$.method');
    IF JSON_TYPE(v_mval) = 'STRING' AND LOWER(JSON_UNQUOTE(v_mval)) IN ('reorganize', 'stage') THEN
      SET v_method = LOWER(JSON_UNQUOTE(v_mval)), v_method_given = TRUE;
    ELSEIF JSON_TYPE(v_mval) <> 'NULL' THEN
      CALL _fail('option method must be ''reorganize'' or ''stage''');
    END IF;
  END IF;
  IF p_source_table IS NOT NULL AND v_method_given THEN
    CALL _fail('option method needs a pmax drain (no source table)');
  END IF;
  IF v_ivl AND v_method = 'stage' THEN
    CALL _fail('option batch_interval does not apply to method stage');
  END IF;
  IF v_ivl AND p_source_table IS NULL THEN
    CALL _fail('option batch_interval needs a source table');
  END IF;
  IF v_ivl AND p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.batch_size') THEN
    CALL _fail('option batch_size cannot be combined with option batch_interval: a batch is one partition interval');
  END IF;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.stage_table') THEN
    SET v_sval = JSON_EXTRACT(p_options, '$.stage_table');
    IF JSON_TYPE(v_sval) = 'STRING' AND CHAR_LENGTH(JSON_UNQUOTE(v_sval)) BETWEEN 1 AND 64 THEN
      SET v_stage_name = JSON_UNQUOTE(v_sval);
    ELSEIF JSON_TYPE(v_sval) <> 'NULL' THEN
      CALL _fail('option stage_table must be a table name of 1 to 64 characters');
    END IF;
  END IF;
  IF v_stage_name IS NOT NULL AND v_method <> 'stage' THEN
    CALL _fail('option stage_table needs a pmax drain with option method stage');
  END IF;
  IF v_allow_trg AND v_method <> 'stage' THEN
    CALL _fail('option allow_triggers needs a pmax drain with option method stage');
  END IF;

  SELECT table_schema, table_name, control_column, control_type, partition_type, partition_method, epoch, has_pmax,
         lock_wait_timeout, partition_data_in_progress, undo_in_progress, partition_data_position
    INTO v_schema, v_table, v_col, v_ctype, v_ptype, v_pm, v_epoch, v_haspmax,
         v_lwt, v_pd, v_undo, v_pos
    FROM part_config WHERE id = v_id;
  SET v_lwt = LEAST(GREATEST(v_lwt, 1), 3600);
  SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table)), v_qcol = _qi(v_col),
      v_mode = IF(p_source_table IS NULL, 'pmax', 'source'),
      v_lock = CONCAT('partman_data_', v_id);
  IF v_undo THEN
    CALL _fail('undo_partition_proc has not finished on this table');
  END IF;
  IF v_pm = 'range_columns_custom' AND v_method = 'stage' THEN
    CALL _fail('option method stage is not supported with time_encoder and time_decoder');
  END IF;
  IF v_ivl AND v_ptype = 'time' AND v_ctype NOT IN ('date', 'datetime', 'timestamp') THEN
    CALL _fail('option batch_interval needs a control column of type date, datetime or timestamp, or a table partitioned by id');
  END IF;

  IF p_source_table IS NOT NULL THEN
    CALL _split_name(p_source_table, v_src_schema, v_src_table);
    IF v_src_schema IS NULL THEN
      CALL _fail('source table must be schema-qualified, e.g. app.events');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = v_src_schema AND TABLE_NAME = v_src_table AND TABLE_TYPE = 'BASE TABLE') THEN
      CALL _fail(CONCAT('source table not found: ', p_source_table));
    END IF;
    IF v_src_schema = v_schema AND v_src_table = v_table THEN
      CALL _fail('the source table is the managed table itself');
    END IF;
    SET v_srcname = CONCAT(v_src_schema, '.', v_src_table),
        v_src_fq = CONCAT(_qi(v_src_schema), '.', _qi(v_src_table));
    -- MIN, MAX and the range of a batch follow the order of the source column: a string column sorts '10' before '5',
    -- and rows would be left behind without an error
    IF v_ivl AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                              WHERE TABLE_SCHEMA = v_src_schema AND TABLE_NAME = v_src_table AND COLUMN_NAME = v_col
                                AND FIND_IN_SET(DATA_TYPE, IF(v_ptype = 'id', 'tinyint,smallint,mediumint,int,bigint,decimal',
                                                              'date,datetime,timestamp'))) THEN
      CALL _fail('option batch_interval needs an integer or date control column in the source; copy by rows');
    END IF;
    CALL _pk_columns(v_src_schema, v_src_table, v_pk, v_pkd, v_arr, v_isnum, v_npk);
    CALL _move_columns(v_src_schema, v_src_table, v_schema, v_table, v_ign, v_cols);
    SET v_ctrl_expr = IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), CONCAT('HEX(MAX(', v_qcol, '))'), CONCAT('MAX(', v_qcol, ')'));
  ELSEIF NOT v_haspmax THEN
    CALL _fail('the table has no pmax partition (has_pmax = 0); there is nothing to drain');
  END IF;

  IF v_dry THEN
    -- the plan only: nothing is created, moved, marked or positioned
    DROP TEMPORARY TABLE IF EXISTS partman_result;
    CREATE TEMPORARY TABLE partman_result (
      action    VARCHAR(32) NOT NULL,
      statement LONGTEXT NULL,
      message   TEXT NULL
    );
    -- MySQL caches TABLE_ROWS for a day by default: read it fresh, as _bounds does
    IF _server_flavor() = 'mysql' THEN
      SET @partman_q = 'SELECT @@SESSION.information_schema_stats_expiry INTO @partman_v';
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      SET v_old_exp = @partman_v;
      SET @partman_q = 'SET SESSION information_schema_stats_expiry = 0';
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
    END IF;
    IF v_mode = 'source' THEN
      SET v_pmax_rows = COALESCE((SELECT TABLE_ROWS FROM information_schema.TABLES
                                   WHERE TABLE_SCHEMA = v_src_schema AND TABLE_NAME = v_src_table), 0);
      SET v_msg = CONCAT(IF(v_pos IS NOT NULL, 'an unfinished run would resume; ', ''), 'copy from ', v_srcname, ', order ', v_order,
                         IF(v_ivl, ', one partition interval per batch',
                            CONCAT(', ', v_size, ' rows per batch, about ', CEILING(v_pmax_rows / v_size), ' batches for about ', v_pmax_rows, ' rows')),
                         IF(v_delete, ', deleting from the source', ''));
      INSERT INTO partman_result VALUES ('partition_data', NULL, v_msg);
      INSERT INTO partman_result VALUES ('partition_data',
        CONCAT('INSERT INTO ', v_fq, ' (', v_cols, ') SELECT ', v_cols, ' FROM ', v_src_fq, ' WHERE <batch> ORDER BY ', v_pk),
        'one statement per batch; the partitions each batch needs are created before it');
    ELSE
      SET v_pmax_rows = COALESCE((SELECT TABLE_ROWS FROM information_schema.PARTITIONS
                                   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME = 'pmax'), 0);
      SET v_msg = CONCAT(IF(v_pos IS NOT NULL, 'an unfinished run would resume; ', ''), 'drain pmax, method ', v_method, ', ', v_size,
                         ' rows per batch, about ', CEILING(v_pmax_rows / v_size), ' batches for about ', v_pmax_rows, ' rows in pmax');
      INSERT INTO partman_result VALUES ('partition_data', NULL, v_msg);
      IF v_method = 'stage' THEN
        INSERT INTO partman_result VALUES ('partition_data',
          CONCAT('CREATE TABLE ', _qi(v_schema), '.', _qi(COALESCE(v_stage_name, CONCAT(LEFT(v_table, 53), '_pmax_stage'))), ' LIKE ', v_fq),
          'staging table; the rows move out of pmax into it and back in after the partitions exist');
      END IF;
      INSERT INTO partman_result VALUES ('partition_data',
        CONCAT('ALTER TABLE ', v_fq, ' REORGANIZE PARTITION pmax INTO (<new partitions up to the newest value>, PARTITION pmax VALUES LESS THAN (MAXVALUE))'),
        'partitions are created upwards from the oldest value in pmax');
    END IF;
    IF v_old_exp IS NOT NULL THEN
      SET @partman_q = CONCAT('SET SESSION information_schema_stats_expiry = ', v_old_exp);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      SET v_old_exp = NULL;
    END IF;
    CALL _log(v_id, 'partition_data', 'dry_run', NULL, v_msg);
    CALL _emit_result(NULL);
    LEAVE pdp;
  END IF;

  IF NOT COALESCE(GET_LOCK(v_lock, 0), 0) THEN
    -- _async_worker matches this text ('another partition_data_proc or undo_partition_proc is running') to leave
    -- the job pending instead of failed; tests/shell/test-async-busy-retry.sh guards it. Change both together.
    CALL _fail('another partition_data_proc or undo_partition_proc is running for this table');
  END IF;
  -- read the flags again under the lock: another run may have changed them since the first read
  SELECT partition_data_in_progress, undo_in_progress, partition_data_position INTO v_pd, v_undo, v_pos
    FROM part_config WHERE id = v_id;
  IF v_undo THEN
    CALL _fail('undo_partition_proc has not finished on this table');
  END IF;

  -- Resume an unfinished run, or start one.
  SET v_lower = NULL, v_total = 0, v_batches = 0, v_rows_in = 0;
  IF v_pd AND v_pos IS NOT NULL THEN
    SET v_resume = TRUE;
  END IF;
  IF v_resume THEN
    IF JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.mode')) <> v_mode THEN
      CALL _fail(CONCAT('an unfinished ', JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.mode')), ' run exists; finish it first'));
    END IF;
    IF v_mode = 'pmax' THEN
      -- a position without method is a reorganize run
      SET v_stored_method = COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.method')), 'reorganize');
      IF v_stored_method <> v_method THEN
        CALL _fail(CONCAT('an unfinished ', v_stored_method, ' drain exists; run it again with option method ', v_stored_method));
      END IF;
    END IF;
    IF v_mode = 'source' THEN
      IF JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.source')) <> v_srcname THEN
        CALL _fail(CONCAT('an unfinished run copies from ', JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.source'))));
      END IF;
      -- a position written before the option existed has no order: it is ASC
      IF COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.order')), 'ASC') <> v_order THEN
        CALL _fail(CONCAT('an unfinished run pages in ', COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.order')), 'ASC'),
                          ' order; run it again with option order ', COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.order')), 'ASC')));
      END IF;
      -- a position written before the option existed has no interval flag: it is a run by rows
      IF COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.interval')), '0') = '1' AND NOT v_ivl THEN
        CALL _fail('an unfinished run copies one partition interval per batch; run it again with option batch_interval');
      END IF;
      IF COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.interval')), '0') <> '1' AND v_ivl THEN
        CALL _fail('an unfinished run copies batch_size rows per batch; run it again without option batch_interval');
      END IF;
      IF v_ivl THEN
        IF JSON_TYPE(JSON_EXTRACT(v_pos, '$.next')) = 'STRING' THEN
          SET v_inext = JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.next'));
        END IF;
        IF v_ptype = 'id' AND v_inext IS NOT NULL AND v_inext NOT REGEXP '^-?[0-9]+$' THEN
          CALL _fail('the stored position does not fit this table; clear partition_data_position and restart');
        END IF;
        SET v_iend = COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.end')), '0') = '1';
      ELSEIF JSON_TYPE(JSON_EXTRACT(v_pos, '$.key')) = 'ARRAY' THEN
        SET v_lower = JSON_EXTRACT(v_pos, '$.key');
      END IF;
      SET v_total = COALESCE(CAST(JSON_EXTRACT(v_pos, '$.rows') AS SIGNED), 0);
      -- a run over a finished copy keeps skipping the keys the target holds; never with delete_source, whose
      -- DELETE must cover exactly the rows copied
      SET v_skip = NOT v_delete AND COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.skip')), '0') = '1';
    ELSEIF v_method = 'stage' THEN
      SET v_phase = COALESCE(JSON_UNQUOTE(JSON_EXTRACT(v_pos, '$.phase')), ''),
          v_sval = JSON_EXTRACT(v_pos, '$.stage');
      IF v_phase NOT IN ('out', 'in', 'done') OR v_sval IS NULL OR JSON_TYPE(v_sval) <> 'STRING'
         OR LEFT(JSON_UNQUOTE(v_sval), CHAR_LENGTH(v_schema) + 1) <> CONCAT(v_schema, '.') THEN
        CALL _fail('the stored position does not fit this table; clear partition_data_position and restart');
      END IF;
      SET v_stored_name = SUBSTRING(JSON_UNQUOTE(v_sval), CHAR_LENGTH(v_schema) + 2);
      IF v_stage_name IS NOT NULL AND v_stage_name <> v_stored_name THEN
        CALL _fail(CONCAT('an unfinished drain stages into ', JSON_UNQUOTE(v_sval), '; option stage_table differs'));
      END IF;
      SET v_stage_name = v_stored_name;
      IF JSON_TYPE(JSON_EXTRACT(v_pos, '$.key')) = 'ARRAY' THEN
        SET v_lower = JSON_EXTRACT(v_pos, '$.key');
      END IF;
      SET v_total = COALESCE(CAST(JSON_EXTRACT(v_pos, '$.rows') AS SIGNED), 0),
          v_rows_in = COALESCE(CAST(JSON_EXTRACT(v_pos, '$.rows_in') AS SIGNED), 0);
    END IF;
  END IF;

  -- The staging table: checks first, then (fresh start only) its creation, before any marker is set.
  IF v_method = 'stage' THEN
    SET SESSION lock_wait_timeout = COALESCE(v_opt_lwt, v_lwt);
    CALL _pk_columns(v_schema, v_table, v_pk, v_pkd, v_arr, v_isnum, v_npk);
    IF NOT v_allow_trg AND EXISTS (SELECT 1 FROM information_schema.TRIGGERS
                                    WHERE EVENT_OBJECT_SCHEMA = v_schema AND EVENT_OBJECT_TABLE = v_table) THEN
      CALL _fail('the table has triggers, which would fire for every staged row; pass allow_triggers to accept that');
    END IF;
    IF v_stage_name IS NULL THEN
      SET v_stage_name = CONCAT(LEFT(v_table, 53), '_pmax_stage');
    END IF;
    SET v_stage_full = CONCAT(v_schema, '.', v_stage_name),
        v_stage_fq = CONCAT(_qi(v_schema), '.', _qi(v_stage_name)),
        v_pmax_from = CONCAT(v_fq, ' PARTITION (pmax)');
    SET v_exists = EXISTS (SELECT 1 FROM information_schema.TABLES
                            WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_stage_name);
    IF v_resume AND v_phase = 'done' THEN
      -- the drain had finished: only the empty staging table, if it is still there, and the marker are left
      IF v_exists THEN
        SET @partman_q = CONCAT('SELECT EXISTS (SELECT 1 FROM ', v_stage_fq, ') INTO @partman_k');
        PREPARE partman_q FROM @partman_q;
        EXECUTE partman_q;
        DEALLOCATE PREPARE partman_q;
        IF @partman_k THEN
          CALL _fail(CONCAT('staging table has rows: ', LEFT(v_stage_full, 66), '; check them, then drop it'));
        END IF;
      END IF;
    ELSEIF v_resume THEN
      IF NOT v_exists THEN
        CALL _fail(CONCAT('staging table not found: ', LEFT(v_stage_full, 46),
                          '; check rows, then clear partition_data_position'));
      END IF;
    ELSE
      IF v_exists THEN
        CALL _fail(CONCAT('staging table already exists: ', v_stage_full, '; drop it or pass stage_table'));
      END IF;
      CALL _exec(v_id, 'partition_data', CONCAT('CREATE TABLE ', v_stage_fq, ' LIKE ', v_fq), FALSE, v_ok, v_msg);
      IF NOT v_ok THEN
        CALL _fail(v_msg);
      END IF;
      CALL _exec(v_id, 'partition_data', CONCAT('ALTER TABLE ', v_stage_fq, ' REMOVE PARTITIONING'), FALSE, v_ok, v_msg);
      IF NOT v_ok THEN
        CALL _exec(v_id, 'partition_data', CONCAT('DROP TABLE ', v_stage_fq), FALSE, v_exists, v_errmsg);
        CALL _fail(v_msg);
      END IF;
    END IF;
    IF v_phase <> 'done' THEN
      CALL _move_columns(v_schema, v_table, v_schema, v_stage_name, NULL, v_cols);
    END IF;
    SET v_ctrl_expr = IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), CONCAT('HEX(MAX(', v_qcol, '))'), CONCAT('MAX(', v_qcol, ')'));
  END IF;

  IF v_resume THEN
    SET v_started = TRUE;
    CALL _log(v_id, 'partition_data', 'ok', NULL, CONCAT('resumed after ', v_total, ' rows'));
  ELSE
    -- a value the interval copy cannot take is refused before the run is marked as started: an unfinished interval run
    -- cannot go on by rows. MIN and MAX of a DECIMAL column with decimals print them, so both checks see every column.
    IF v_mode = 'source' AND v_ivl AND v_ptype = 'id' THEN
      SET @partman_cmax = NULL, @partman_k = NULL;
      SET @partman_q = CONCAT('SELECT CAST(MIN(', v_qcol, ') AS CHAR), CAST(MAX(', v_qcol, ') AS CHAR) INTO @partman_k, @partman_cmax FROM ', v_src_fq);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      SET v_icur = @partman_k;
      IF v_icur REGEXP '^-?[0-9]+$' AND CAST(v_icur AS DECIMAL(65,0)) >= CAST('-9223372036854775808' AS DECIMAL(65,0)) THEN
        SET v_icur = @partman_cmax;
      END IF;
      IF v_icur NOT REGEXP '^-?[0-9]+$' THEN
        CALL _fail(CONCAT('batch_interval needs integer control values in the source, found: ', LEFT(v_icur, 30)));
      END IF;
      IF CAST(v_icur AS DECIMAL(65,0)) NOT BETWEEN CAST('-9223372036854775808' AS DECIMAL(65,0))
                                               AND CAST('9223372036854775807' AS DECIMAL(65,0)) THEN
        CALL _fail(CONCAT('batch_interval: control value past the signed BIGINT range, copy by rows: ', LEFT(v_icur, 20)));
      END IF;
      SET v_icur = NULL;
    END IF;
    UPDATE part_config
       SET partition_data_in_progress = 1,
           partition_data_position = IF(v_mode = 'source',
                                        IF(v_ivl, JSON_OBJECT('mode', 'source', 'source', v_srcname, 'order', v_order, 'interval', 1, 'next', NULL, 'end', 0, 'rows', 0),
                                                  JSON_OBJECT('mode', 'source', 'source', v_srcname, 'order', v_order, 'key', NULL, 'rows', 0)),
                                     IF(v_method = 'stage', JSON_OBJECT('mode', 'pmax', 'method', 'stage', 'phase', 'out', 'stage', v_stage_full,
                                                                         'key', NULL, 'rows', 0, 'rows_in', 0),
                                                            JSON_OBJECT('mode', 'pmax', 'slices', 0)))
     WHERE id = v_id;
    SET v_started = TRUE;
    CALL _log(v_id, 'partition_data', 'ok', NULL,
              IF(v_mode = 'source', CONCAT('started: copy from ', v_srcname, IF(v_order = 'DESC', IF(v_ivl, ' in descending order', ' in descending key order'), ''), IF(v_ivl, ', one partition interval per batch', ''), IF(v_delete, ', deleting from the source', '')),
                 IF(v_method = 'stage', CONCAT('started: drain pmax through ', v_stage_full), 'started: drain pmax')));
  END IF;

  -- A fresh copy that keeps the source rows, and whose first row (in paging order) the target already holds, is a
  -- call after a finished copy: it skips the keys the target holds and copies only the rows that are new. A target
  -- that lacks the first row is an ordinary copy, where a duplicate key is an error (delete_source needs none of
  -- this: the copied rows are gone from the source).
  IF v_mode = 'source' AND NOT v_resume AND NOT v_delete THEN
    SET @partman_k = NULL;
    SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_k FROM (SELECT ', v_pk, ' FROM ', v_src_fq, ' ORDER BY ',
                            IF(v_order = 'DESC', v_pkd, v_pk), ' LIMIT 1) AS f WHERE (', v_pk, ') IN (SELECT ', v_pk, ' FROM ', v_fq, ')');
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
    SET v_skip = COALESCE(@partman_k, 0) > 0;
    IF v_skip THEN
      UPDATE part_config SET partition_data_position = JSON_SET(partition_data_position, '$.skip', 1) WHERE id = v_id;
    END IF;
  END IF;

  -- partitions are computed in the time zone of the table
  CALL _tz_enter(v_id);
  SET SESSION lock_wait_timeout = COALESCE(v_opt_lwt, v_lwt);

  IF v_mode = 'source' AND v_ivl THEN
    -- One batch per partition interval: the oldest (newest with DESC) value still to move gives the interval, found
    -- as the partition that holds it after creating the partitions up to it; the batch is every row of the source in
    -- [value, upper bound) (DESC: [lower bound, value]). The position is the bound the next interval starts from, so
    -- intervals without rows are skipped by the MIN/MAX and the source need not shrink (no delete_source).
    interval_batches: LOOP
      IF v_iend THEN
        SET v_finished = TRUE;
        LEAVE interval_batches;
      END IF;
      SET v_nlit = IF(v_inext IS NULL, NULL, IF(v_ptype = 'time', QUOTE(v_inext), v_inext));
      SET @partman_cmax = NULL;
      SET @partman_q = CONCAT('SELECT CAST(', IF(v_order = 'DESC', 'MAX(', 'MIN('), v_qcol, ') AS CHAR) INTO @partman_cmax FROM ', v_src_fq,
                              IF(v_nlit IS NULL, '', CONCAT(' WHERE ', v_qcol, IF(v_order = 'DESC', ' < ', ' >= '), v_nlit)));
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      SET v_icur = @partman_cmax;
      IF v_icur IS NULL THEN
        SET v_finished = TRUE;
        LEAVE interval_batches;
      END IF;
      -- checked before the start too, but the source may take writes during the copy.
      -- the value goes unquoted into the batch predicate: only an integer may (the source column can be DECIMAL)
      IF v_ptype = 'id' AND v_icur NOT REGEXP '^-?[0-9]+$' THEN
        CALL _fail(CONCAT('batch_interval needs integer control values in the source, found: ', LEFT(v_icur, 30)));
      END IF;
      -- an integer past BIGINT would be cut by the CAST below, and its rows would stay in the source without a word
      IF v_ptype = 'id' AND CAST(v_icur AS DECIMAL(65,0)) NOT BETWEEN CAST('-9223372036854775808' AS DECIMAL(65,0))
                                                                  AND CAST('9223372036854775807' AS DECIMAL(65,0)) THEN
        CALL _fail(CONCAT('batch_interval: control value past the signed BIGINT range, copy by rows: ', LEFT(v_icur, 20)));
      END IF;
      IF v_max_batches IS NOT NULL AND v_batches >= v_max_batches THEN
        LEAVE interval_batches;
      END IF;
      CALL _load_wait(v_max_thr, v_max_hist, v_max_app, v_max_wait, v_pause);
      IF v_pause IS NOT NULL THEN
        LEAVE interval_batches;
      END IF;
      SET v_pname = NULL, v_ilo = NULL, v_ihi = NULL;
      IF v_ptype = 'time' THEN
        SET v_vt = CAST(LEFT(v_icur, 19) AS DATETIME);
        CALL _create_until(v_id, 'time', v_vt, NULL, TRUE);
        CALL _bounds(v_id, 0);
        SELECT name, DATE_FORMAT(lower_t, IF(v_ctype = 'date', '%Y-%m-%d', '%Y-%m-%d %H:%i:%s')),
                     DATE_FORMAT(upper_t, IF(v_ctype = 'date', '%Y-%m-%d', '%Y-%m-%d %H:%i:%s'))
          INTO v_pname, v_ilo, v_ihi
          FROM _partition_bounds
         WHERE (lower_t IS NULL OR lower_t <= v_vt) AND (upper_t IS NULL OR v_vt < upper_t)
         ORDER BY pos LIMIT 1;
      ELSE
        SET v_vi = CAST(v_icur AS SIGNED);
        CALL _create_until(v_id, 'id', NULL, v_vi, TRUE);
        CALL _bounds(v_id, 0);
        SELECT name, CAST(lower_i AS CHAR), CAST(upper_i AS CHAR)
          INTO v_pname, v_ilo, v_ihi
          FROM _partition_bounds
         WHERE (lower_i IS NULL OR lower_i <= v_vi) AND (upper_i IS NULL OR v_vi < upper_i)
         ORDER BY pos LIMIT 1;
      END IF;
      IF v_pname IS NULL OR (v_order = 'ASC' AND v_ihi IS NULL) THEN
        CALL _fail(CONCAT('no partition with an upper bound holds the value ', v_icur, '; stopped'));
      END IF;
      IF v_ptype = 'time' THEN
        SET v_nlit = QUOTE(v_icur);
      ELSE
        SET v_nlit = v_icur;
      END IF;
      IF v_order = 'DESC' THEN
        SET v_where = CONCAT(v_qcol, ' <= ', v_nlit,
                             IF(v_ilo IS NULL, '', CONCAT(' AND ', v_qcol, ' >= ', IF(v_ptype = 'time', QUOTE(v_ilo), v_ilo)))),
            v_newnext = v_ilo, v_iend = (v_ilo IS NULL);
      ELSE
        SET v_where = CONCAT(v_qcol, ' >= ', v_nlit, ' AND ', v_qcol, ' < ', IF(v_ptype = 'time', QUOTE(v_ihi), v_ihi)),
            v_newnext = v_ihi;
      END IF;
      SET v_in_txn = TRUE;
      START TRANSACTION;
      SET v_wh_run = IF(v_skip, CONCAT('(', v_where, ') AND (', v_pk, ') NOT IN (SELECT ', v_pk, ' FROM ', v_fq, ')'), v_where);
      CALL _batch_copy(v_src_fq, v_fq, v_cols, v_pk, v_wh_run, v_delete, v_rows);
      SET v_total = v_total + v_rows, v_batches = v_batches + 1, v_inext = v_newnext;
      UPDATE part_config
         SET partition_data_position = JSON_OBJECT('mode', 'source', 'source', v_srcname, 'order', v_order, 'interval', 1,
                                                   'next', v_inext, 'end', CAST(v_iend AS SIGNED), 'rows', CAST(v_total AS SIGNED),
                                                   'skip', CAST(v_skip AS SIGNED))
       WHERE id = v_id;
      COMMIT AND NO CHAIN NO RELEASE;
      SET v_in_txn = FALSE;
      CALL _log(v_id, 'partition_data', 'ok', NULL,
                CONCAT('batch ', v_batches, ': ', v_rows, ' rows, ', v_total, ' in total, interval ', v_pname));
      IF v_sleep > 0 THEN
        DO SLEEP(v_sleep);
      END IF;
    END LOOP;
  ELSEIF v_mode = 'source' THEN
    copy: LOOP
      CALL _batch_range(v_src_fq, v_pk, v_pkd, v_arr, v_isnum, v_order, v_lower, v_size, v_ctrl_expr, v_where, v_upper, v_cmax);
      IF v_upper IS NULL THEN
        SET v_finished = TRUE;
        LEAVE copy;
      END IF;
      IF v_max_batches IS NOT NULL AND v_batches >= v_max_batches THEN
        LEAVE copy;
      END IF;
      CALL _load_wait(v_max_thr, v_max_hist, v_max_app, v_max_wait, v_pause);
      IF v_pause IS NOT NULL THEN
        LEAVE copy;
      END IF;
      -- the partitions for the batch, before its transaction: DDL commits
      IF v_cmax IS NOT NULL THEN
        IF v_ptype = 'time' THEN
          CALL _decode_value(v_id, v_cmax, v_cmax_t);
          CALL _create_until(v_id, 'time', v_cmax_t, NULL, TRUE);
        ELSE
          CALL _create_until(v_id, 'id', NULL, CAST(v_cmax AS SIGNED), TRUE);
        END IF;
      END IF;
      SET v_in_txn = TRUE;
      START TRANSACTION;
      SET v_wh_run = IF(v_skip, CONCAT('(', v_where, ') AND (', v_pk, ') NOT IN (SELECT ', v_pk, ' FROM ', v_fq, ')'), v_where);
      CALL _batch_copy(v_src_fq, v_fq, v_cols, v_pk, v_wh_run, v_delete, v_rows);
      SET v_total = v_total + v_rows, v_batches = v_batches + 1, v_lower = v_upper;
      UPDATE part_config
         SET partition_data_position = JSON_OBJECT('mode', 'source', 'source', v_srcname, 'order', v_order, 'key', JSON_EXTRACT(v_upper, '$'), 'rows', CAST(v_total AS SIGNED),
                                                   'skip', CAST(v_skip AS SIGNED))
       WHERE id = v_id;
      COMMIT AND NO CHAIN NO RELEASE;
      SET v_in_txn = FALSE;
      CALL _log(v_id, 'partition_data', 'ok', NULL,
                CONCAT('batch ', v_batches, ': ', v_rows, ' rows, ', v_total, ' in total, up to key ', v_upper));
      IF v_sleep > 0 THEN
        DO SLEEP(v_sleep);
      END IF;
    END LOOP;
  ELSEIF v_method = 'stage' THEN
    -- Phase out: the rows of pmax, in primary key order, into the staging table; row locks only, no DDL on the
    -- table. A pass that reaches the end starts again from the beginning, as rows may have arrived behind the
    -- cursor; the phase ends when a batch taken from the beginning is not full (or finds no row). Rows that
    -- keep arriving in pmax therefore cannot hold the phase open: the few left are moved by the split in phase in.
    -- Phase in: the staging table is the source of a copy with delete, as in source mode, after creating the
    -- partitions each batch needs (pmax holds almost nothing now, so splitting it is cheap).
    staging: LOOP
      IF v_phase = 'done' THEN
        SET v_finished = TRUE;
        LEAVE staging;
      END IF;
      IF v_phase = 'out' THEN
        IF v_out_done THEN
          SET v_upper = NULL, v_lower = NULL;
        ELSE
          SET v_from_start = (v_lower IS NULL);
          CALL _batch_range(v_pmax_from, v_pk, v_pkd, v_arr, v_isnum, 'ASC', v_lower, v_size, NULL, v_where, v_upper, v_cmax);
        END IF;
        IF v_upper IS NULL THEN
          IF v_lower IS NOT NULL THEN
            SET v_lower = NULL;
            ITERATE staging;
          END IF;
          SET v_phase = 'in';
          UPDATE part_config
             SET partition_data_position = JSON_OBJECT('mode', 'pmax', 'method', 'stage', 'phase', 'in', 'stage', v_stage_full,
                                                       'key', NULL, 'rows', CAST(v_total AS SIGNED), 'rows_in', CAST(v_rows_in AS SIGNED))
           WHERE id = v_id;
          CALL _log(v_id, 'partition_data', 'ok', NULL,
                    CONCAT('phase out done: ', v_total, ' rows staged in ', v_stage_full, '; copying them back'));
          ITERATE staging;
        END IF;
        IF v_max_batches IS NOT NULL AND v_batches >= v_max_batches THEN
          LEAVE staging;
        END IF;
        CALL _load_wait(v_max_thr, v_max_hist, v_max_app, v_max_wait, v_pause);
        IF v_pause IS NOT NULL THEN
          LEAVE staging;
        END IF;
        SET v_in_txn = TRUE;
        START TRANSACTION;
        CALL _batch_copy(v_pmax_from, v_stage_fq, v_cols, v_pk, v_where, TRUE, v_rows);
        SET v_total = v_total + v_rows, v_batches = v_batches + 1, v_lower = v_upper;
        UPDATE part_config
           SET partition_data_position = JSON_OBJECT('mode', 'pmax', 'method', 'stage', 'phase', 'out', 'stage', v_stage_full,
                                                     'key', JSON_EXTRACT(v_upper, '$'), 'rows', CAST(v_total AS SIGNED), 'rows_in', CAST(v_rows_in AS SIGNED))
         WHERE id = v_id;
        COMMIT AND NO CHAIN NO RELEASE;
        SET v_in_txn = FALSE;
        CALL _log(v_id, 'partition_data', 'ok', NULL,
                  CONCAT('batch ', v_batches, ': ', v_rows, ' rows staged, ', v_total, ' in total, up to key ', v_upper));
        IF v_from_start AND v_rows < v_size THEN
          SET v_out_done = TRUE;
        END IF;
      ELSE
        CALL _batch_range(v_stage_fq, v_pk, v_pkd, v_arr, v_isnum, 'ASC', v_lower, v_size, v_ctrl_expr, v_where, v_upper, v_cmax);
        IF v_upper IS NULL THEN
          IF v_lower IS NOT NULL THEN
            -- nothing after the position: look from the beginning before the staging table is dropped
            SET v_lower = NULL;
            ITERATE staging;
          END IF;
          SET v_finished = TRUE;
          LEAVE staging;
        END IF;
        IF v_max_batches IS NOT NULL AND v_batches >= v_max_batches THEN
          LEAVE staging;
        END IF;
        CALL _load_wait(v_max_thr, v_max_hist, v_max_app, v_max_wait, v_pause);
        IF v_pause IS NOT NULL THEN
          LEAVE staging;
        END IF;
        -- the partitions for the batch, before its transaction: DDL commits
        IF v_cmax IS NOT NULL THEN
          IF v_ptype = 'time' THEN
            CALL _decode_value(v_id, v_cmax, v_cmax_t);
            CALL _create_until(v_id, 'time', v_cmax_t, NULL, TRUE);
          ELSE
            CALL _create_until(v_id, 'id', NULL, CAST(v_cmax AS SIGNED), TRUE);
          END IF;
        END IF;
        SET v_in_txn = TRUE;
        START TRANSACTION;
        CALL _batch_copy(v_stage_fq, v_fq, v_cols, v_pk, v_where, TRUE, v_rows);
        SET v_rows_in = v_rows_in + v_rows, v_batches = v_batches + 1, v_lower = v_upper;
        UPDATE part_config
           SET partition_data_position = JSON_OBJECT('mode', 'pmax', 'method', 'stage', 'phase', 'in', 'stage', v_stage_full,
                                                     'key', JSON_EXTRACT(v_upper, '$'), 'rows', CAST(v_total AS SIGNED), 'rows_in', CAST(v_rows_in AS SIGNED))
         WHERE id = v_id;
        COMMIT AND NO CHAIN NO RELEASE;
        SET v_in_txn = FALSE;
        CALL _log(v_id, 'partition_data', 'ok', NULL,
                  CONCAT('batch ', v_batches, ': ', v_rows, ' rows copied back, ', v_rows_in, ' in total, up to key ', v_upper));
      END IF;
      IF v_sleep > 0 THEN
        DO SLEEP(v_sleep);
      END IF;
    END LOOP;
  ELSE
    -- Slices: the partitions up to the value batch_size rows into pmax (in control order), or up to its last
    -- value. The REORGANIZE moves every row that falls into the new partitions out of pmax.
    SET v_prev = NULL;
    drain: LOOP
      SET @partman_cmax = NULL;
      SET @partman_q = CONCAT('SELECT ', IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), CONCAT('HEX(', v_qcol, ')'), v_qcol),
                              ' INTO @partman_cmax FROM ', v_fq, ' PARTITION (pmax) ORDER BY ', v_qcol,
                              ' LIMIT 1 OFFSET ', v_size - 1);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      IF @partman_cmax IS NULL THEN
        SET @partman_q = CONCAT('SELECT ', IF(v_pm IN ('range_columns_uuid7', 'range_columns_uuid1'), CONCAT('HEX(MAX(', v_qcol, '))'), CONCAT('MAX(', v_qcol, ')')),
                                ' INTO @partman_cmax FROM ', v_fq, ' PARTITION (pmax)');
        PREPARE partman_q FROM @partman_q;
        EXECUTE partman_q;
        DEALLOCATE PREPARE partman_q;
      END IF;
      IF @partman_cmax IS NULL THEN
        SET v_finished = TRUE;
        LEAVE drain;
      END IF;
      IF v_max_batches IS NOT NULL AND v_batches >= v_max_batches THEN
        LEAVE drain;
      END IF;
      CALL _load_wait(v_max_thr, v_max_hist, v_max_app, v_max_wait, v_pause);
      IF v_pause IS NOT NULL THEN
        LEAVE drain;
      END IF;
      SET v_cmax = CAST(@partman_cmax AS CHAR);
      IF v_prev IS NOT NULL AND v_cmax = v_prev THEN
        CALL _fail('pmax did not shrink after a slice; stopped');
      END IF;
      SET v_prev = v_cmax;
      IF v_ptype = 'time' THEN
        CALL _decode_value(v_id, v_cmax, v_cmax_t);
        CALL _create_until(v_id, 'time', v_cmax_t, NULL, TRUE);
      ELSE
        CALL _create_until(v_id, 'id', NULL, CAST(v_cmax AS SIGNED), TRUE);
      END IF;
      SET v_batches = v_batches + 1;
      UPDATE part_config SET partition_data_position = JSON_OBJECT('mode', 'pmax', 'slices', CAST(v_batches AS SIGNED)) WHERE id = v_id;
      CALL _log(v_id, 'partition_data', 'ok', NULL, CONCAT('slice ', v_batches, ': partitions created up to ', v_cmax));
      IF v_sleep > 0 THEN
        DO SLEEP(v_sleep);
      END IF;
    END LOOP;
  END IF;

  IF v_finished THEN
    IF v_method = 'stage' THEN
      -- the staging table is empty: record that before it is dropped, so that a failure from here on leaves a
      -- position a rerun can finish from
      UPDATE part_config
         SET partition_data_position = JSON_OBJECT('mode', 'pmax', 'method', 'stage', 'phase', 'done', 'stage', v_stage_full,
                                                   'key', NULL, 'rows', CAST(v_total AS SIGNED), 'rows_in', CAST(v_rows_in AS SIGNED))
       WHERE id = v_id;
      CALL _exec(v_id, 'partition_data', CONCAT('DROP TABLE IF EXISTS ', v_stage_fq), FALSE, v_ok, v_msg);
      IF NOT v_ok THEN
        CALL _fail(v_msg);
      END IF;
    END IF;
    UPDATE part_config SET partition_data_in_progress = 0, partition_data_position = NULL WHERE id = v_id;
    CALL _log(v_id, 'partition_data', 'ok', NULL,
              IF(v_mode = 'source', CONCAT('done: ', v_total, ' rows'),
                 IF(v_method = 'stage', CONCAT('done: pmax is empty, ', v_rows_in, ' rows moved through ', v_stage_full), 'done: pmax is empty')));
    -- a failure is logged by _exec (analyze, error) and does not fail the move, which is complete
    IF v_analyze THEN
      CALL _exec(v_id, 'analyze', CONCAT('ANALYZE TABLE ', v_fq), FALSE, v_ok, v_msg);
    END IF;
  ELSEIF v_pause IS NOT NULL THEN
    CALL _log(v_id, 'partition_data', 'ok', NULL,
              CONCAT('paused: ', v_pause, ', run stopped'));
  ELSE
    CALL _log(v_id, 'partition_data', 'ok', NULL,
              CONCAT('stopped after ', v_batches, ' batches (option batches); run again to resume'));
  END IF;
  CALL _tz_leave(v_old_tz);
  SET SESSION lock_wait_timeout = v_old_lwt;
  DO RELEASE_LOCK(v_lock);
END$$

DELIMITER ;
