DROP PROCEDURE IF EXISTS convert_cutover;

DELIMITER $$

-- Day D of converting a large plain table into a partitioned one: p_table is the plain table that takes the
-- traffic, p_new (<t>_new, managed, partitioned, filled up to D-1 by partition_data_proc) is its replacement.
-- In one call: validate, raise the AUTO_INCREMENT of p_new, swap the names with one atomic RENAME TABLE
-- (p_table TO <t>_old, p_new TO p_table; no LOCK TABLES, so MySQL and MariaDB alike), copy the tail (rows of
-- <t>_old that p_new lacks, idempotent), verify (the checks of convert_verify, strict, over the rows up to the highest key
-- of <t>_old: the new table is taking writes by then), and move the part_config row of p_new
-- to the final name. Every step is in part_log (action convert_cutover).
-- Validation refuses ('partman: ...'): p_new not managed or not partitioned, both names in part_config, a partition_data_proc or undo
-- not finished, p_table partitioned already, a foreign key on or to p_table, different columns, no primary key,
-- an <t>_old that exists or whose name is longer than 64 characters, tables of two schemas. A call after the
-- conversion is done says "already converted"; after one that stopped behind the swap it says that it did not finish.
-- Options, all optional:
--   dry_run              true = validate, then return the plan and the statements without running them
--   auto_increment_margin  default 1000: the counter of p_new goes to at least max(id of p_table) + margin, and at
--                        least the counter of p_table, before every attempt of the RENAME (ids handed out to the old
--                        table during one attempt must stay below it, else the call fails with "id collision")
--   lock_wait_timeout    seconds for the ALTER and the RENAME (default: the table's lock_wait_timeout in part_config).
--                        A transaction that holds a metadata lock on p_table makes the RENAME wait; after that time
--                        (and lock_retries tries, lock_retry_sleep apart, from part_config) the call stops with
--                        both names and all data as they were
--   batch_size           rows per tail batch (default 10000)
--   pre_verify           true (default) = before the swap, compare p_table and p_new below the watermark (the
--                        highest key already in p_new) and stop when they differ; false = skip, for tables so large
--                        that this was done with convert_verify beforehand
--   old_name             name for the old table (default <t>_old)
--   rollback             true = undo a conversion: p_table (partitioned) and the old table swap back in one RENAME,
--                        rows written to the partitioned table meanwhile are copied to the plain one (option
--                        copy_back), and the part_config row is named p_new again. Call it as
--                        convert_cutover(t, t_new, '{"rollback": true}'): the same two names as the forward call
--   copy_back            rollback only, default true
-- The part_config row follows the live table: it is renamed right after the RENAME, forward and rollback, before the
-- tail and the verification. After the RENAME a failure (the tail, the verification, an id collision) leaves
-- the names swapped and says so; after a forward call the rollback call restores them. Rollback copies inserted rows
-- only: updates and deletes made on the partitioned table are not copied back (deleted rows reappear). Result set and partman.partman_result, one row per step: step, action, statement, message.
-- Takes GET_LOCK('partman.maintenance') like the scheduled run (so maintenance never works on the tables in
-- between) and GET_LOCK('partman_data_<id>') so no partition_data_proc runs. A dry run takes neither.
CREATE PROCEDURE convert_cutover(IN p_table VARCHAR(261), IN p_new VARCHAR(261), IN p_options JSON)
BEGIN
  DECLARE v_ts, v_tn, v_ns, v_nn VARCHAR(64);
  DECLARE v_old VARCHAR(80);
  DECLARE v_id INT UNSIGNED;
  DECLARE v_renamed BIGINT UNSIGNED;
  DECLARE v_val JSON;
  DECLARE v_dry, v_rollback, v_pre, v_copyback TINYINT;
  DECLARE v_margin, v_batch, v_lwt_opt BIGINT;
  DECLARE v_lwt INT UNSIGNED;
  DECLARE v_pd, v_undo TINYINT;
  DECLARE v_key VARCHAR(64);
  DECLARE v_wm0, v_wm TEXT;
  DECLARE v_rows BIGINT;
  DECLARE v_rs, v_rn BIGINT;
  DECLARE v_cs, v_cn DECIMAL(40,0);
  DECLARE v_ok TINYINT;
  DECLARE v_msg TEXT;
  DECLARE v_where TEXT;
  DECLARE v_collision TEXT;
  DECLARE v_gone BIGINT;
  DECLARE v_gen VARCHAR(64);
  DECLARE v_locked, v_dlocked, v_started BOOL DEFAULT FALSE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT;
    IF v_dlocked THEN
      DO RELEASE_LOCK(CONCAT('partman_data_', v_id));
    END IF;
    IF v_locked THEN
      DO RELEASE_LOCK('partman.maintenance');
    END IF;
    IF v_started THEN
      CALL _log(v_id, 'convert_cutover', 'error', NULL,
                CONCAT(CASE
                         WHEN COALESCE(@partman_cv_swapped, 0) = 0 THEN 'failed, no name changed: '
                         WHEN v_rollback THEN CONCAT('rollback failed after the RENAME: ', p_table, ' is the plain table again and part_config names ',
                                                     p_new, '. Updates and deletes made on the partitioned table are not copied back, and its new rows may be missing from ',
                                                     p_table, ': compare them before dropping ', p_new, ': ')
                         ELSE CONCAT('failed after the RENAME, the names are swapped (convert_cutover(', p_table, ', ', p_new, ', {"rollback": true}) restores them): ')
                       END, v_msg));
    END IF;
    RESIGNAL;
  END;

  CALL _option_keys(p_options, 'dry_run,auto_increment_margin,lock_wait_timeout,batch_size,pre_verify,old_name,rollback,copy_back');
  CALL _option_bool(p_options, 'dry_run', 0, FALSE, v_dry);
  CALL _option_bool(p_options, 'rollback', 0, FALSE, v_rollback);
  CALL _option_bool(p_options, 'pre_verify', 1, FALSE, v_pre);
  CALL _option_bool(p_options, 'copy_back', 1, FALSE, v_copyback);
  CALL _option_int(p_options, 'auto_increment_margin', 1000, 0, 1000000000000, FALSE, v_margin);
  CALL _option_int(p_options, 'batch_size', 10000, 1, 1000000, FALSE, v_batch);
  CALL _option_int(p_options, 'lock_wait_timeout', NULL, 1, 3600, TRUE, v_lwt_opt);
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.old_name') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.old_name');
    IF JSON_TYPE(v_val) = 'STRING' AND CHAR_LENGTH(JSON_UNQUOTE(v_val)) BETWEEN 1 AND 64 THEN
      SET v_old = JSON_UNQUOTE(v_val);
    ELSEIF JSON_TYPE(v_val) <> 'NULL' THEN
      CALL _fail('option old_name must be a string of 1 to 64 characters');
    END IF;
  END IF;

  CALL _split_name(p_table, v_ts, v_tn);
  CALL _split_name(p_new, v_ns, v_nn);
  IF v_tn IS NULL OR v_nn IS NULL THEN
    CALL _fail('table names must be schema.table');
  END IF;
  IF v_ts <> v_ns THEN
    CALL _fail('the table and its new table must be in the same schema');
  END IF;
  IF v_tn = v_nn THEN
    CALL _fail('the table and its new table are the same table');
  END IF;
  IF v_old IS NULL THEN
    SET v_old = CONCAT(v_tn, '_old');
    IF CHAR_LENGTH(v_old) > 64 THEN
      CALL _fail(CONCAT('the old table name is too long (', CHAR_LENGTH(v_old), ' > 64): give option old_name'));
    END IF;
  END IF;
  IF v_old IN (v_tn, v_nn) THEN
    CALL _fail('option old_name must differ from both table names');
  END IF;

  IF NOT v_rollback THEN
    -- ---- validation, forward ----
    SET v_id = _config_id(p_new);
    IF v_id IS NULL THEN
      SET v_id = _config_id(p_table);
      IF v_id IS NOT NULL AND _convert_partitioned(v_ts, v_tn) THEN
        -- a crash or an error behind the RENAME leaves no 'done' row after it: the old table may be the only full copy.
        -- The old table is not looked for: it may have another name (old_name) or be dropped already
        SELECT MAX(id) INTO v_renamed FROM part_log
         WHERE config_id = v_id AND action = 'convert_cutover' AND status = 'ok' AND statement LIKE 'RENAME TABLE%';
        IF v_renamed IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM part_log WHERE config_id = v_id AND id > v_renamed
                              AND action = 'convert_cutover' AND message LIKE 'done: %') THEN
          CALL _fail('names are swapped, but that call did not finish: rows may be missing. Keep the old table, see part_log');
        END IF;
        CALL _fail(CONCAT('already converted: ', LEFT(p_table, 64), ' is partitioned and managed (rollback: option rollback)'));
      END IF;
      CALL _fail(CONCAT('not managed: ', LEFT(COALESCE(p_new, 'NULL'), 64)));
    END IF;
    IF NOT _convert_exists(v_ts, v_tn) THEN
      CALL _fail(CONCAT('table not found: ', p_table));
    END IF;
    IF NOT _convert_exists(v_ns, v_nn) THEN
      CALL _fail(CONCAT('table not found: ', p_new));
    END IF;
    IF NOT _convert_partitioned(v_ns, v_nn) THEN
      CALL _fail(CONCAT(p_new, ' is not a partitioned table'));
    END IF;
    IF _convert_partitioned(v_ts, v_tn) THEN
      CALL _fail(CONCAT(p_table, ' is already partitioned'));
    END IF;
    IF EXISTS (SELECT 1 FROM information_schema.REFERENTIAL_CONSTRAINTS WHERE CONSTRAINT_SCHEMA = v_ts AND TABLE_NAME = v_tn)
       OR EXISTS (SELECT 1 FROM information_schema.REFERENTIAL_CONSTRAINTS
                   WHERE UNIQUE_CONSTRAINT_SCHEMA = v_ts AND REFERENCED_TABLE_NAME = v_tn) THEN
      CALL _fail(CONCAT(LEFT(p_table, 64), ' has a foreign key (or is referenced by one): partitioned tables cannot have them'));
    END IF;
    IF _convert_column_diff(v_ts, v_tn, v_ns, v_nn) > 0 THEN
      CALL _fail('the table and its new table do not have the same columns');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = v_ts AND TABLE_NAME = v_tn AND INDEX_NAME = 'PRIMARY') THEN
      CALL _fail(CONCAT('no primary key: ', p_table));
    END IF;
    IF _convert_exists(v_ts, v_old) THEN
      CALL _fail(CONCAT('table already exists: ', v_ts, '.', v_old));
    END IF;
  ELSE
    -- ---- validation, rollback ----
    SET v_id = COALESCE(_config_id(p_table), _config_id(p_new));
    IF v_id IS NULL THEN
      CALL _fail(CONCAT('not managed: ', LEFT(p_table, 30), ' and ', LEFT(p_new, 30), ' are in part_config under neither name'));
    END IF;
    IF NOT _convert_exists(v_ts, v_tn) OR NOT _convert_partitioned(v_ts, v_tn) THEN
      CALL _fail(CONCAT(p_table, ' is not a partitioned table: nothing to roll back'));
    END IF;
    IF NOT _convert_exists(v_ts, v_old) OR _convert_partitioned(v_ts, v_old) THEN
      CALL _fail(CONCAT('the old plain table ', v_ts, '.', v_old, ' was not found'));
    END IF;
    IF _convert_exists(v_ns, v_nn) THEN
      CALL _fail(CONCAT('table already exists: ', p_new));
    END IF;
    IF _convert_column_diff(v_ts, v_tn, v_ts, v_old) > 0 THEN
      CALL _fail('the table and the old table do not have the same columns');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = v_ts AND TABLE_NAME = v_old AND INDEX_NAME = 'PRIMARY') THEN
      CALL _fail(CONCAT('no primary key: ', v_ts, '.', v_old));
    END IF;
  END IF;
  -- the row of v_id takes the other name behind the RENAME: a leftover row there would stop the call half way
  IF _config_id(p_table) IS NOT NULL AND _config_id(p_new) IS NOT NULL THEN
    CALL _fail('both names are in part_config: remove the row that is not of the partitioned table with config_cleanup');
  END IF;
  -- a column generated on one side only would be recomputed by a copy, and its stored values lost
  IF NOT v_rollback OR v_copyback THEN
    SELECT MIN(a.COLUMN_NAME) INTO v_gen
      FROM information_schema.COLUMNS a
      JOIN information_schema.COLUMNS b ON b.TABLE_SCHEMA = a.TABLE_SCHEMA AND b.COLUMN_NAME = a.COLUMN_NAME
     WHERE a.TABLE_SCHEMA = v_ts AND a.TABLE_NAME = v_tn AND b.TABLE_NAME = IF(v_rollback, v_old, v_nn)
       AND COALESCE(a.GENERATION_EXPRESSION, '') <> COALESCE(b.GENERATION_EXPRESSION, '');
    IF v_gen IS NOT NULL THEN
      CALL _fail(CONCAT('the two tables differ in the generated column ', v_gen));
    END IF;
  END IF;
  SELECT partition_data_in_progress, undo_in_progress,
         LEAST(GREATEST(COALESCE(v_lwt_opt, lock_wait_timeout), 1), 3600)
    INTO v_pd, v_undo, v_lwt FROM part_config WHERE id = v_id;
  IF v_pd OR v_undo THEN
    CALL _fail('partition_data_proc or undo_partition_proc has not finished on this table');
  END IF;

  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    step      INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
    action    VARCHAR(32) NOT NULL,
    statement LONGTEXT NULL,
    message   TEXT NULL
  );
  SET @partman_run_id = NULL, @partman_cv_swapped = 0;
  INSERT INTO partman_result (action, message)
  VALUES ('validate', CONCAT('ok: ', IF(v_rollback, 'rollback of ', 'convert '), p_table, IF(v_rollback, ' to ', ' with '),
                             IF(v_rollback, CONCAT(v_ts, '.', v_old), p_new), ', old table ', v_old,
                             IF(v_dry, ' (dry run)', '')));

  IF NOT v_dry THEN
    IF COALESCE(GET_LOCK('partman.maintenance', v_lwt), 0) <> 1 THEN
      CALL _fail('a maintenance run or another manual call holds the lock partman.maintenance; try again later');
    END IF;
    SET v_locked = TRUE;
    IF COALESCE(GET_LOCK(CONCAT('partman_data_', v_id), 0), 0) <> 1 THEN
      CALL _fail('partition_data_proc is running on this table; wait for it to finish');
    END IF;
    SET v_dlocked = TRUE;
  END IF;
  SET v_started = NOT v_dry;
  CALL _log(v_id, 'convert_cutover', IF(v_dry, 'dry_run', 'ok'), NULL,
            CONCAT(IF(v_rollback, 'rollback', 'cutover'), ' of ', p_table, ' with ', p_new, ' started, old table ', v_old,
                   ', lock_wait_timeout ', v_lwt, ', margin ', v_margin));

  IF NOT v_rollback THEN
    -- ---- forward: verify what was copied, swap, tail, verify, config ----
    SELECT COLUMN_NAME INTO v_key FROM information_schema.STATISTICS
     WHERE TABLE_SCHEMA = v_ts AND TABLE_NAME = v_tn AND INDEX_NAME = 'PRIMARY' AND SEQ_IN_INDEX = 1;
    IF v_pre THEN
      CALL _convert_maxkey(v_ns, v_nn, v_key, NULL, v_wm0);
      IF v_wm0 IS NULL THEN
        INSERT INTO partman_result (action, message) VALUES ('pre_verify', 'skipped: the new table is empty');
      ELSEIF v_dry THEN
        INSERT INTO partman_result (action, message)
        VALUES ('pre_verify', CONCAT('would compare ', p_table, ' and ', p_new, ' where ', _qi(v_key), ' < ', v_wm0));
      ELSE
        SET v_where = CONCAT(_qi(v_key), ' < ', v_wm0);
        CALL _convert_verify_core(v_id, v_ts, v_tn, v_ns, v_nn, NULL, v_where, 1, v_rs, v_rn, v_cs, v_cn, v_ok, v_msg);
        IF NOT v_ok THEN
          CALL _fail(CONCAT('verification failed before the swap, nothing changed: ', v_msg));
        END IF;
        INSERT INTO partman_result (action, message) VALUES ('pre_verify', v_msg);
      END IF;
    ELSE
      INSERT INTO partman_result (action, message) VALUES ('pre_verify', 'skipped (pre_verify is off)');
    END IF;

    CALL _convert_swap(v_id, v_ts, v_tn, v_nn, v_old, v_tn, v_margin, v_lwt, v_batch, v_dry, TRUE, v_tn,
                       v_pre, v_rows, v_wm, v_collision, v_gone);

    IF v_dry THEN
      INSERT INTO partman_result (action, message)
      VALUES ('verify', CONCAT('would compare ', p_table, ' with ', v_old, ' (strict)'));
      INSERT INTO partman_result (action, statement, message)
      VALUES ('config', CONCAT('UPDATE part_config SET table_name = ', QUOTE(v_tn), ' WHERE id = ', v_id),
              CONCAT('would name the part_config row ', v_tn, ' instead of ', v_nn));
    ELSE
      -- _convert_swap has named the part_config row v_tn, together with the RENAME: it follows the live table whatever
      -- the tail and the checks below say
      IF v_collision IS NOT NULL THEN
        CALL _fail(v_collision);
      END IF;
      IF v_gone > 0 THEN
        CALL _fail(CONCAT('names are swapped, but ', LEFT(v_gone, 20), ' rows of the new table are not in the old one, see part_log'));
      END IF;
      -- the old table is frozen, the new one takes writes: compare up to the highest key of the old one
      CALL _convert_maxkey(v_ts, v_old, v_key, NULL, v_wm0);
      SET v_where = IF(v_wm0 IS NULL, '1 = 0', CONCAT(_qi(v_key), ' <= ', v_wm0));
      CALL _convert_verify_core(v_id, v_ts, v_old, v_ts, v_tn, NULL, v_where, 1, v_rs, v_rn, v_cs, v_cn, v_ok, v_msg);
      IF NOT v_ok THEN
        CALL _log(v_id, 'convert_cutover', 'error', NULL,
                  CONCAT('part_config names ', v_tn, '. Rows above the highest key of ', v_old, ' were not compared. An update or delete made on ',
                         v_tn, ' since the swap also shows as a difference, and a rollback does not copy it back. So does an insert with a key below that highest one: ', v_msg));
        CALL _fail(CONCAT('verification failed after the swap (names are swapped, rollback restores them): ', v_msg));
      END IF;
      INSERT INTO partman_result (action, message) VALUES ('verify', v_msg);
      CALL _log(v_id, 'convert_cutover', 'ok', NULL,
                CONCAT('done: ', p_table, ' is the partitioned table, ', v_old, ' the old one; ', v_rows, ' tail rows; part_config row now ', v_tn));
      INSERT INTO partman_result (action, message) VALUES ('config', CONCAT('part_config row renamed from ', v_nn, ' to ', v_tn));
    END IF;
  ELSE
    -- ---- rollback: swap back, copy rows written to the partitioned table, verify, config ----
    CALL _convert_swap(v_id, v_ts, v_tn, v_old, v_nn, v_old, v_margin, v_lwt, v_batch, v_dry, v_copyback, v_nn,
                       FALSE, v_rows, v_wm, v_collision, v_gone);
    IF v_dry THEN
      INSERT INTO partman_result (action, statement, message)
      VALUES ('config', CONCAT('UPDATE part_config SET table_name = ', QUOTE(v_nn), ' WHERE id = ', v_id),
              CONCAT('would name the part_config row ', v_nn));
    ELSE
      -- _convert_swap has named the part_config row p_new, together with the RENAME
      IF v_collision IS NOT NULL THEN
        CALL _fail(v_collision);
      END IF;
      IF v_copyback THEN
        SELECT COLUMN_NAME INTO v_key FROM information_schema.STATISTICS
         WHERE TABLE_SCHEMA = v_ts AND TABLE_NAME = v_tn AND INDEX_NAME = 'PRIMARY' AND SEQ_IN_INDEX = 1;
        CALL _convert_maxkey(v_ns, v_nn, v_key, NULL, v_wm0);
        SET v_where = IF(v_wm0 IS NULL, '1 = 0', CONCAT(_qi(v_key), ' <= ', v_wm0));
        CALL _convert_verify_core(v_id, v_ts, v_tn, v_ns, v_nn, NULL, v_where, 1, v_rs, v_rn, v_cs, v_cn, v_ok, v_msg);
        IF NOT v_ok THEN
          CALL _fail(CONCAT('rollback done but the tables differ: ', v_msg));
        END IF;
        INSERT INTO partman_result (action, message) VALUES ('verify', v_msg);
      END IF;
      CALL _log(v_id, 'convert_cutover', 'ok', NULL,
                CONCAT('rolled back: ', p_table, ' is the plain table, ', p_new, ' the partitioned one; ', v_rows,
                       ' rows copied back; part_config row now ', v_nn));
      INSERT INTO partman_result (action, message) VALUES ('config', CONCAT('part_config row named ', v_nn));
    END IF;
  END IF;

  IF v_dlocked THEN
    DO RELEASE_LOCK(CONCAT('partman_data_', v_id));
    SET v_dlocked = FALSE;
  END IF;
  IF v_locked THEN
    DO RELEASE_LOCK('partman.maintenance');
    SET v_locked = FALSE;
  END IF;
  CALL _emit_result('step');
END$$

DELIMITER ;
