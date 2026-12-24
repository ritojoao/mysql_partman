DROP PROCEDURE IF EXISTS _convert_swap;

DELIMITER $$

-- Behind convert_cutover, forward and rollback: swap the names of two tables of one schema, then carry the rows over.
--   p_live   the table that takes the traffic now; it becomes p_park
--   p_next   the table that takes the name p_live
--   p_plain  the one of the two that is the plain table (p_live going forward, p_next on rollback): its primary key
--            says which rows the other lacks
-- Steps: (1) read the watermark, the highest key of p_next, when the first primary key column is the AUTO_INCREMENT
-- one; any other key may get new rows below it, so then there is none and the tail looks at every row; when p_tail,
-- keep the primary keys p_next holds from the watermark up (all of them without one) in the temporary table
-- partman_tail_keys, read before p_next takes traffic; (2) before
-- every attempt of the RENAME, raise the AUTO_INCREMENT of p_next to at least the counter of p_live and
-- max(id of p_live) + p_margin, so p_next never hands out an id p_live handed out (p_live takes inserts while the
-- RENAME waits); (3) one RENAME TABLE p_live TO p_park, p_next TO p_live under lock_wait_timeout = p_lwt (retried as
-- the part_config row says); no LOCK TABLES, so the same sequence runs on MySQL and MariaDB; then, when p_cfg_name is
-- not NULL, the part_config row is renamed to it at once; (4) when p_tail, the rows of p_park from the watermark up
-- whose key p_next did not hold at (1) (_convert_tail): a row deleted from p_live after the RENAME is in that list and
-- so is not inserted again. A failure before the RENAME leaves the names as they were. @partman_cv_swapped is
-- 1 from the moment the RENAME has succeeded. p_collision is NULL, or says that max(id) of p_park reached the counter
-- given to p_next: ids may be in both tables, and the caller must fail.
-- Forward only (p_plain = p_live), the kept keys are also looked up in the old table: one that is missing there was
-- deleted after its row was copied, and the new table would bring the row back (_convert_gone). With p_pre the lookup
-- also runs before the RENAME and a missing key fails there, with nothing changed; the caller has compared the rows
-- below the watermark by then. After the RENAME the old table is frozen, so the second lookup is final and covers the
-- rows below the watermark too: p_gone is then the number of such rows (0 = none), nothing is deleted, the first
-- keys are in part_log, and the caller must fail.
-- Rows are appended to the temporary table partman_result (action, statement, message) of the caller; p_dry
-- runs nothing and only logs and lists the statements.
CREATE PROCEDURE _convert_swap(IN p_cfg INT UNSIGNED, IN p_schema VARCHAR(64), IN p_live VARCHAR(64),
                               IN p_next VARCHAR(64), IN p_park VARCHAR(64), IN p_plain VARCHAR(64),
                               IN p_margin BIGINT, IN p_lwt INT UNSIGNED, IN p_batch BIGINT, IN p_dry BOOL,
                               IN p_tail BOOL, IN p_cfg_name VARCHAR(64), IN p_pre BOOL, OUT p_rows BIGINT,
                               OUT p_wm TEXT, OUT p_collision TEXT, OUT p_gone BIGINT)
BEGIN
  DECLARE v_auto, v_key VARCHAR(64);
  DECLARE v_join, v_kjoin, v_pk, v_opk, v_idx, v_from_wm TEXT;
  DECLARE v_c_live, v_c_next, v_target BIGINT UNSIGNED;
  DECLARE v_max, v_new BIGINT UNSIGNED;
  DECLARE v_try, v_retries, v_sleep INT UNSIGNED DEFAULT 0;
  DECLARE v_errno INT DEFAULT 0;
  DECLARE v_cols TEXT;
  DECLARE v_wm_key BOOL;
  DECLARE v_sql TEXT;
  DECLARE v_ok BOOL;
  DECLARE v_msg TEXT;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_qs VARCHAR(70) DEFAULT CONCAT(_qi(p_schema), '.');
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET SESSION lock_wait_timeout = v_old_lwt;
    RESIGNAL;
  END;

  SET p_rows = 0, p_wm = NULL, p_collision = NULL, p_gone = 0, @partman_cv_swapped = 0;

  -- the key of the plain table: its first primary key column finds the tail, all of them identify a row
  SELECT COLUMN_NAME INTO v_key FROM information_schema.STATISTICS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_plain AND INDEX_NAME = 'PRIMARY' AND SEQ_IN_INDEX = 1;
  IF v_key IS NULL THEN
    CALL _fail(CONCAT('no primary key: ', p_schema, '.', p_plain));
  END IF;
  SELECT GROUP_CONCAT(CONCAT('n.', _qi(COLUMN_NAME), ' = o.', _qi(COLUMN_NAME)) ORDER BY SEQ_IN_INDEX SEPARATOR ' AND '),
         GROUP_CONCAT(CONCAT('k.', _qi(COLUMN_NAME), ' = o.', _qi(COLUMN_NAME)) ORDER BY SEQ_IN_INDEX SEPARATOR ' AND '),
         GROUP_CONCAT(_qi(COLUMN_NAME) ORDER BY SEQ_IN_INDEX SEPARATOR ', '),
         GROUP_CONCAT(CONCAT('o.', _qi(COLUMN_NAME)) ORDER BY SEQ_IN_INDEX SEPARATOR ', '),
         GROUP_CONCAT(CONCAT(_qi(COLUMN_NAME), IF(SUB_PART IS NULL, '', CONCAT('(', SUB_PART, ')')))
                      ORDER BY SEQ_IN_INDEX SEPARATOR ', ')
    INTO v_join, v_kjoin, v_pk, v_opk, v_idx FROM information_schema.STATISTICS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_plain AND INDEX_NAME = 'PRIMARY';

  SET SESSION lock_wait_timeout = p_lwt;
  CALL _move_columns(p_schema, p_live, p_schema, p_next, NULL, v_cols);

  -- 1. the watermark
  SELECT COUNT(*) INTO v_wm_key FROM information_schema.COLUMNS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_plain AND COLUMN_NAME = v_key AND EXTRA LIKE '%auto_increment%';
  IF v_wm_key THEN
    CALL _convert_maxkey(p_schema, p_next, v_key, NULL, p_wm);
  END IF;
  SET v_from_wm = IF(p_wm IS NULL, '1 = 1', CONCAT('o.', _qi(v_key), ' >= ', p_wm));
  -- the keys p_next holds before it takes traffic: after the RENAME a key missing from it may just have been deleted
  IF p_tail AND NOT p_dry THEN
    DROP TEMPORARY TABLE IF EXISTS partman_tail_keys;
    SET @partman_cv_sql = CONCAT('CREATE TEMPORARY TABLE partman_tail_keys (PRIMARY KEY (', v_idx, ')) ENGINE=InnoDB AS SELECT ',
                                 v_pk, ' FROM ', v_qs, _qi(p_next), ' LIMIT 0');
    PREPARE partman_cv FROM @partman_cv_sql;
    EXECUTE partman_cv;
    DEALLOCATE PREPARE partman_cv;
    SET @partman_cv_sql = CONCAT('INSERT INTO partman_tail_keys (', v_pk, ') SELECT ', v_opk, ' FROM ', v_qs, _qi(p_next),
                                 ' o WHERE ', v_from_wm);
    PREPARE partman_cv FROM @partman_cv_sql;
    EXECUTE partman_cv;
    DEALLOCATE PREPARE partman_cv;
    IF p_pre AND p_plain = p_live THEN
      CALL _convert_gone(p_cfg, p_schema, p_live, p_next, v_kjoin, v_join, NULL, p_gone);
      IF p_gone > 0 THEN
        DROP TEMPORARY TABLE IF EXISTS partman_tail_keys;
        CALL _fail(CONCAT('nothing changed: ', LEFT(p_gone, 20), ' rows of the new table are not in the old one, see part_log'));
      END IF;
    END IF;
  END IF;

  -- 2. and 3. the counter, then the RENAME; both again on every retry
  SELECT COLUMN_NAME INTO v_auto FROM information_schema.COLUMNS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_live AND EXTRA LIKE '%auto_increment%' LIMIT 1;
  SET v_retries = LEAST(COALESCE((SELECT lock_retries FROM part_config WHERE id = p_cfg), 3), 100),
      v_sleep = LEAST(COALESCE((SELECT lock_retry_sleep FROM part_config WHERE id = p_cfg), 2), 3600);
  SET v_sql = CONCAT('RENAME TABLE ', v_qs, _qi(p_live), ' TO ', v_qs, _qi(p_park), ', ', v_qs, _qi(p_next), ' TO ', v_qs, _qi(p_live));
  attempt: LOOP
    SET v_try = v_try + 1, v_errno = 0, v_msg = NULL;
    IF v_auto IS NOT NULL THEN
      CALL _convert_counter(p_schema, p_live, v_c_live);
      CALL _convert_counter(p_schema, p_next, v_c_next);
      SET @partman_cv_sql = CONCAT('SELECT MAX(', _qi(v_auto), ') INTO @partman_cv_max FROM ', v_qs, _qi(p_live));
      PREPARE partman_cv FROM @partman_cv_sql;
      EXECUTE partman_cv;
      DEALLOCATE PREPARE partman_cv;
      SET v_max = COALESCE(@partman_cv_max, 0);
      SET v_new = GREATEST(COALESCE(v_c_live, 1), v_max + p_margin, COALESCE(v_c_next, 1));
      IF v_target IS NULL OR v_new > v_target THEN
        SET v_target = v_new;
        SET @partman_cv_sql = CONCAT('ALTER TABLE ', v_qs, _qi(p_next), ' AUTO_INCREMENT = ', v_target);
        CALL _exec(p_cfg, 'convert_cutover', @partman_cv_sql, p_dry, v_ok, v_msg);
        IF NOT v_ok THEN
          SET SESSION lock_wait_timeout = v_old_lwt;
          CALL _fail(CONCAT('cutover aborted, no name changed: ', v_msg));
        END IF;
        INSERT INTO partman_result (action, statement, message)
        VALUES ('auto_increment', CONCAT('ALTER TABLE ', v_qs, _qi(p_next), ' AUTO_INCREMENT = ', v_target),
                CONCAT(IF(p_dry, 'would raise', 'raised'), ' the counter of ', p_next, ' from ', COALESCE(v_c_next, 1), ' to ',
                       v_target, ' (counter of ', p_live, ' ', COALESCE(v_c_live, 1), ', max id ', v_max, ', margin ', p_margin, ')'));
      END IF;
    END IF;
    IF p_dry THEN
      CALL _exec(p_cfg, 'convert_cutover', v_sql, p_dry, v_ok, v_msg);
      LEAVE attempt;
    END IF;
    BEGIN
      DECLARE EXIT HANDLER FOR SQLEXCEPTION
        GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
      SET @partman_ddl = v_sql;
      PREPARE partman_ddl FROM @partman_ddl;
      EXECUTE partman_ddl;
    END;
    BEGIN
      DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
      DEALLOCATE PREPARE partman_ddl;
      SET @partman_ddl = NULL;
    END;
    IF v_errno = 0 THEN
      CALL _log(p_cfg, 'convert_cutover', 'ok', v_sql, NULL);
      LEAVE attempt;
    ELSEIF v_errno IN (1205, 1213) AND v_try <= v_retries THEN
      CALL _log(p_cfg, 'convert_cutover', 'retry', v_sql, CONCAT('attempt ', v_try, ', errno ', v_errno, ': ', v_msg));
      DO SLEEP(v_sleep);
    ELSE
      CALL _log(p_cfg, 'convert_cutover', 'error', v_sql, CONCAT('attempt ', v_try, ', errno ', v_errno, ': ', v_msg));
      SET SESSION lock_wait_timeout = v_old_lwt;
      CALL _fail(CONCAT('cutover aborted, no name changed: ', v_msg));
    END IF;
  END LOOP;
  SET SESSION lock_wait_timeout = v_old_lwt;
  INSERT INTO partman_result (action, statement, message)
  VALUES ('rename', v_sql, IF(p_dry, 'would swap the names in one atomic statement', 'swapped the names in one atomic statement'));
  IF NOT p_dry THEN
    SET @partman_cv_swapped = 1;
    IF p_cfg_name IS NOT NULL THEN
      UPDATE part_config SET table_name = p_cfg_name WHERE id = p_cfg;
      -- the RENAME cannot be rolled back, so with autocommit off the new name must not be either;
      -- NO CHAIN NO RELEASE: the caller's completion_type must not open a transaction or close the session here
      COMMIT AND NO CHAIN NO RELEASE;
    END IF;
    IF v_auto IS NOT NULL THEN
      SET @partman_cv_sql = CONCAT('SELECT MAX(', _qi(v_auto), ') INTO @partman_cv_max FROM ', v_qs, _qi(p_park));
      PREPARE partman_cv FROM @partman_cv_sql;
      EXECUTE partman_cv;
      DEALLOCATE PREPARE partman_cv;
      SET v_max = COALESCE(@partman_cv_max, 0);
      IF v_max >= v_target THEN
        SET p_collision = CONCAT('id collision, ids ', v_target, ' to ', v_max, ' of ', p_park, ' may be reused in ', p_live);
      END IF;
    END IF;
  END IF;

  -- 4. the tail
  SET v_sql = CONCAT('INSERT INTO ', v_qs, _qi(p_live), ' (', v_cols, ') SELECT ', v_cols, ' FROM ', v_qs, _qi(p_park),
                     ' o WHERE ', v_from_wm, ' AND NOT EXISTS (SELECT 1 FROM partman_tail_keys k WHERE ', v_kjoin, ')',
                     ' AND NOT EXISTS (SELECT 1 FROM ', v_qs, _qi(p_live), ' n WHERE ', v_join, ')');
  IF NOT p_tail THEN
    INSERT INTO partman_result (action, statement, message) VALUES ('tail', NULL, 'skipped (copy_back is off)');
  ELSEIF p_dry THEN
    INSERT INTO partman_result (action, statement, message)
    VALUES ('tail', v_sql, CONCAT('would copy in batches of ', p_batch, ' the rows of ', p_park, ' that ', p_live, ' lacks'));
  ELSE
    CALL _convert_tail(p_schema, p_park, p_schema, p_live, v_pk, v_opk, v_from_wm, v_kjoin, v_join, p_batch, p_rows);
    IF p_plain = p_live THEN
      CALL _convert_gone(p_cfg, p_schema, p_park, p_live, v_kjoin, v_join,
                         IF(p_wm IS NULL, NULL, CONCAT('n.', _qi(v_key), ' < ', p_wm)), p_gone);
    END IF;
    DROP TEMPORARY TABLE IF EXISTS partman_tail_keys;
    CALL _log(p_cfg, 'convert_cutover', 'ok', v_sql, CONCAT('tail: ', p_rows, ' rows copied from ', p_park, ' to ', p_live));
    INSERT INTO partman_result (action, statement, message)
    VALUES ('tail', v_sql, CONCAT(p_rows, ' rows copied from ', p_park, ' to ', p_live));
  END IF;
END$$

DELIMITER ;
