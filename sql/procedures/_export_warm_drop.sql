DROP PROCEDURE IF EXISTS _export_warm_drop;

DELIMITER $$

-- Drop the archive tables whose export is verified and older than export_warm_retention ('<n> <unit>', n >= 1;
-- NULL = never). A table is dropped only when its manifest row is 'verified' with rows_table = rows_exported, finished_at
-- is older than the retention, the table still exists and COUNT(*) of it still equals the manifest. Otherwise it stays
-- and an alert is logged. A table that restore_partition created ('[partman:restored]' in its comment) is never dropped.
-- Nor is a table that retention marked '[partman:unexported]' (archived after that export): it stays, with an alert.
-- A table with INVISIBLE columns is never dropped either: the export does not hold their values, so its manifest row
-- becomes 'failed' and an alert is logged. The caller sets lock_wait_timeout. A failure sets p_failed and does not stop the next tables.
CREATE PROCEDURE _export_warm_drop(IN p_id INT UNSIGNED, IN p_dry_run BOOL, OUT p_failed BOOL)
BEGIN
  DECLARE v_schema, v_table, v_as, v_at, v_part VARCHAR(64);
  DECLARE v_wr VARCHAR(32);
  DECLARE v_unit VARCHAR(8);
  DECLARE v_n, v_rows, v_cnt BIGINT;
  DECLARE v_cut DATETIME;
  DECLARE v_eid, v_last BIGINT UNSIGNED DEFAULT 0;
  DECLARE v_ok BOOL;
  DECLARE v_comment VARCHAR(2048);
  DECLARE v_msg TEXT;
  DECLARE v_errno INT;

  SET p_failed = FALSE;
  SELECT table_schema, table_name, export_warm_retention INTO v_schema, v_table, v_wr FROM part_config WHERE id = p_id;
  IF v_wr IS NOT NULL AND v_wr <> '' THEN
    IF NOT (v_wr REGEXP '^[0-9]{1,9} (second|minute|hour|day|week|month|year)s?$')
       OR CAST(SUBSTRING_INDEX(v_wr, ' ', 1) AS UNSIGNED) < 1 THEN
      CALL _log(p_id, 'export_drop', 'alert', NULL,
                CONCAT('export_warm_retention must be ''<n> <unit>'' with n >= 1, got ''', v_wr, ''': no archive table dropped'));
      SET p_failed = TRUE;
    ELSE
      SET v_n = CAST(SUBSTRING_INDEX(v_wr, ' ', 1) AS UNSIGNED),
          v_unit = UPPER(TRIM(TRAILING 'S' FROM SUBSTRING_INDEX(v_wr, ' ', -1))),
          v_cut = _time_add(NOW(), -v_n, v_unit);
      IF v_cut IS NULL THEN
        CALL _log(p_id, 'export_drop', 'alert', NULL, CONCAT('export_warm_retention ''', v_wr, ''' is out of range'));
        SET p_failed = TRUE;
      ELSE
        next_row: LOOP
          SET v_eid = (SELECT MIN(id) FROM part_export
                        WHERE parent_schema = v_schema AND parent_table = v_table AND status = 'verified'
                          AND rows_table = rows_exported AND finished_at < v_cut AND archive_table IS NOT NULL
                          AND id > v_last);
          IF v_eid IS NULL THEN
            LEAVE next_row;
          END IF;
          SET v_last = v_eid;
          SELECT archive_schema, archive_table, partition_name, rows_table INTO v_as, v_at, v_part, v_rows
            FROM part_export WHERE id = v_eid;
          IF NOT (v_as = v_schema AND v_at = v_table)
             AND EXISTS (SELECT 1 FROM information_schema.TABLES
                          WHERE TABLE_SCHEMA = v_as AND TABLE_NAME = v_at AND TABLE_TYPE = 'BASE TABLE'
                            AND TABLE_COMMENT NOT LIKE '%[partman:restored]%') THEN
            SET v_comment = (SELECT TABLE_COMMENT FROM information_schema.TABLES
                              WHERE TABLE_SCHEMA = v_as AND TABLE_NAME = v_at);
            IF v_comment LIKE '%[partman:unexported]%' THEN
              CALL _log(p_id, 'export_drop', 'alert', NULL,
                        CONCAT('archive table ', v_at, ' not dropped: it was archived after the verified export of partition ',
                               v_part, ', which does not hold its rows. Rename it, or export it yourself and drop it'));
              SET p_failed = TRUE;
              ITERATE next_row;
            END IF;
            SET v_cnt = NULL, v_errno = 0, v_msg = NULL;
            BEGIN
              DECLARE EXIT HANDLER FOR SQLEXCEPTION
                GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
              SET @partman_rows = NULL;
              SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_rows FROM ', _qi(v_as), '.', _qi(v_at));
              PREPARE partman_q FROM @partman_q;
              EXECUTE partman_q;
              DEALLOCATE PREPARE partman_q;
              SET v_cnt = @partman_rows;
            END;
            IF EXISTS (SELECT 1 FROM information_schema.COLUMNS
                        WHERE TABLE_SCHEMA = v_as AND TABLE_NAME = v_at
                          AND EXTRA LIKE '%INVISIBLE%' AND EXTRA NOT REGEXP 'VIRTUAL|STORED') THEN
              -- 'failed' so that making the columns VISIBLE does not let the old export, without them, pass later
              IF NOT p_dry_run THEN
                UPDATE part_export SET status = 'failed', error = 'export lacks the INVISIBLE columns of the archive table'
                 WHERE id = v_eid;
              END IF;
              CALL _log(p_id, 'export_drop', 'alert', NULL,
                        CONCAT('archive table ', v_at, ' not dropped: the export lacks its INVISIBLE columns. Make them VISIBLE',
                               ', remove the old export file and export again'));
              SET p_failed = TRUE;
            ELSEIF v_errno <> 0 THEN
              CALL _log(p_id, 'export_drop', 'error', NULL,
                        CONCAT('archive table ', v_at, ' not dropped, count failed: errno ', v_errno, ': ', v_msg));
              SET p_failed = TRUE;
            ELSEIF v_cnt <> v_rows THEN
              CALL _log(p_id, 'export_drop', 'alert', NULL,
                        CONCAT('archive table ', v_at, ' not dropped: it has ', v_cnt, ' rows, the manifest ', v_rows));
              SET p_failed = TRUE;
            ELSE
              CALL _exec(p_id, 'export_drop', CONCAT('DROP TABLE ', _qi(v_as), '.', _qi(v_at)), p_dry_run, v_ok, v_msg);
              IF NOT v_ok THEN
                SET p_failed = TRUE;
              END IF;
            END IF;
          END IF;
        END LOOP;
      END IF;
    END IF;
  END IF;
END$$

DELIMITER ;
