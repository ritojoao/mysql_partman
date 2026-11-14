DROP PROCEDURE IF EXISTS _convert_swap;

DELIMITER $$

-- Behind convert_cutover, forward and rollback: swap the names of two tables of one schema, then carry the rows over.
--   p_live   the table that takes the traffic now; it becomes p_park
--   p_next   the table that takes the name p_live
--   p_plain  the one of the two that is the plain table (p_live going forward, p_next on rollback): its primary key
--            says which rows the other lacks
-- Steps: (1) raise the AUTO_INCREMENT of p_next to at least the counter of p_live and max(id of p_live) + p_margin,
-- before the RENAME, so p_next never hands out an id p_live handed out; (2) read the watermark, the highest key
-- of p_next; (3) one RENAME TABLE p_live TO p_park, p_next TO p_live under lock_wait_timeout = p_lwt (retried by _exec
-- as the part_config row says); no LOCK TABLES, so the same sequence runs on MySQL and MariaDB; (4) when p_tail,
-- the rows of p_park from the watermark up that p_live lacks (_convert_tail). A failure before the RENAME leaves the
-- names as they were. @partman_cv_swapped is 1 from the moment the RENAME has succeeded.
-- Rows are appended to the temporary table partman_result (action, statement, message) of the caller; p_dry
-- runs nothing and only logs and lists the statements.
CREATE PROCEDURE _convert_swap(IN p_cfg INT UNSIGNED, IN p_schema VARCHAR(64), IN p_live VARCHAR(64),
                               IN p_next VARCHAR(64), IN p_park VARCHAR(64), IN p_plain VARCHAR(64),
                               IN p_margin BIGINT, IN p_lwt INT UNSIGNED, IN p_batch BIGINT, IN p_dry BOOL,
                               IN p_tail BOOL, OUT p_rows BIGINT, OUT p_wm TEXT)
BEGIN
  DECLARE v_auto, v_key VARCHAR(64);
  DECLARE v_join TEXT;
  DECLARE v_c_live, v_c_next, v_target BIGINT UNSIGNED;
  DECLARE v_max BIGINT UNSIGNED;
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

  SET p_rows = 0, p_wm = NULL, @partman_cv_swapped = 0;

  -- the key of the plain table: its first primary key column finds the tail, all of them identify a row
  SELECT COLUMN_NAME INTO v_key FROM information_schema.STATISTICS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_plain AND INDEX_NAME = 'PRIMARY' AND SEQ_IN_INDEX = 1;
  IF v_key IS NULL THEN
    CALL _fail(CONCAT('no primary key: ', p_schema, '.', p_plain));
  END IF;
  SELECT GROUP_CONCAT(CONCAT('n.', _qi(COLUMN_NAME), ' = o.', _qi(COLUMN_NAME)) ORDER BY SEQ_IN_INDEX SEPARATOR ' AND ')
    INTO v_join FROM information_schema.STATISTICS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_plain AND INDEX_NAME = 'PRIMARY';

  SET SESSION lock_wait_timeout = p_lwt;

  -- 1. the counter
  SELECT COLUMN_NAME INTO v_auto FROM information_schema.COLUMNS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_live AND EXTRA LIKE '%auto_increment%' LIMIT 1;
  IF v_auto IS NOT NULL THEN
    CALL _convert_counter(p_schema, p_live, v_c_live);
    CALL _convert_counter(p_schema, p_next, v_c_next);
    SET @partman_cv_sql = CONCAT('SELECT MAX(', _qi(v_auto), ') INTO @partman_cv_max FROM ', v_qs, _qi(p_live));
    PREPARE partman_cv FROM @partman_cv_sql;
    EXECUTE partman_cv;
    DEALLOCATE PREPARE partman_cv;
    SET v_max = COALESCE(@partman_cv_max, 0);
    SET v_target = GREATEST(COALESCE(v_c_live, 1), v_max + p_margin, COALESCE(v_c_next, 1));
    SET v_sql = CONCAT('ALTER TABLE ', v_qs, _qi(p_next), ' AUTO_INCREMENT = ', v_target);
    CALL _exec(p_cfg, 'convert_cutover', v_sql, p_dry, v_ok, v_msg);
    IF NOT v_ok THEN
      SET SESSION lock_wait_timeout = v_old_lwt;
      CALL _fail(CONCAT('cutover aborted, no name changed: ', v_msg));
    END IF;
    INSERT INTO partman_result (action, statement, message)
    VALUES ('auto_increment', v_sql, CONCAT(IF(p_dry, 'would raise', 'raised'), ' the counter of ', p_next, ' from ',
            COALESCE(v_c_next, 1), ' to ', v_target, ' (counter of ', p_live, ' ', COALESCE(v_c_live, 1), ', max id ', v_max,
            ', margin ', p_margin, ')'));
  END IF;

  -- 2. the watermark
  SET @partman_cv_sql = CONCAT('SELECT CAST(MAX(', _qi(v_key), ') AS CHAR) INTO @partman_cv_wm FROM ', v_qs, _qi(p_next));
  PREPARE partman_cv FROM @partman_cv_sql;
  EXECUTE partman_cv;
  DEALLOCATE PREPARE partman_cv;
  SET p_wm = @partman_cv_wm;

  -- 3. the RENAME
  SET v_sql = CONCAT('RENAME TABLE ', v_qs, _qi(p_live), ' TO ', v_qs, _qi(p_park), ', ', v_qs, _qi(p_next), ' TO ', v_qs, _qi(p_live));
  CALL _exec(p_cfg, 'convert_cutover', v_sql, p_dry, v_ok, v_msg);
  SET SESSION lock_wait_timeout = v_old_lwt;
  IF NOT v_ok THEN
    CALL _fail(CONCAT('cutover aborted, no name changed: ', v_msg));
  END IF;
  INSERT INTO partman_result (action, statement, message)
  VALUES ('rename', v_sql, IF(p_dry, 'would swap the names in one atomic statement', 'swapped the names in one atomic statement'));
  IF NOT p_dry THEN
    SET @partman_cv_swapped = 1;
  END IF;

  -- 4. the tail
  SET v_sql = CONCAT('INSERT INTO ', v_qs, _qi(p_live), ' SELECT o.* FROM ', v_qs, _qi(p_park), ' o WHERE o.', _qi(v_key),
                     IF(p_wm IS NULL, ' IS NOT NULL', CONCAT(' >= ', QUOTE(p_wm))),
                     ' AND NOT EXISTS (SELECT 1 FROM ', v_qs, _qi(p_live), ' n WHERE ', v_join, ')');
  IF NOT p_tail THEN
    INSERT INTO partman_result (action, statement, message) VALUES ('tail', NULL, 'skipped (copy_back is off)');
  ELSEIF p_dry THEN
    INSERT INTO partman_result (action, statement, message)
    VALUES ('tail', v_sql, CONCAT('would copy in batches of ', p_batch, ' the rows of ', p_park, ' that ', p_live, ' lacks'));
  ELSE
    CALL _convert_tail(p_schema, p_park, p_schema, p_live, v_key, v_join, p_wm, p_batch, p_rows);
    CALL _log(p_cfg, 'convert_cutover', 'ok', v_sql, CONCAT('tail: ', p_rows, ' rows copied from ', p_park, ' to ', p_live));
    INSERT INTO partman_result (action, statement, message)
    VALUES ('tail', v_sql, CONCAT(p_rows, ' rows copied from ', p_park, ' to ', p_live));
  END IF;
END$$

DELIMITER ;
