DROP PROCEDURE IF EXISTS check_default;

DELIMITER $$

-- Managed tables that have rows in pmax (the catch-all partition), as a result set and in
-- partman.partman_result: table_schema, table_name, row_count. An empty result means every table is clean.
--   p_exact_count  0 or NULL = existence only: a LIMIT 1 probe, row_count is 1 (cheap on any size)
--                  1 = exact COUNT(*) of pmax (reads all of its rows)
-- A table configured without a pmax partition (has_pmax = 0, option "pmax": false, LIST layouts), or one
-- that no longer exists (errors 1146, 1049), has lost its pmax partition (1735) or is not partitioned any more (1747,
-- after undo_partition with the configuration kept), is skipped silently.
-- Any other error (lock wait timeout, deadlock, missing privilege) is raised to the caller, never hidden,
-- so a table is not reported clean by accident; the temporary partman_result is left as it was.
CREATE PROCEDURE check_default(IN p_exact_count TINYINT)
BEGIN
  DECLARE v_done BOOL DEFAULT FALSE;
  DECLARE v_failed BOOL DEFAULT FALSE;
  DECLARE v_schema, v_table VARCHAR(64);
  DECLARE v_fq TEXT;
  DECLARE cur CURSOR FOR SELECT table_schema, table_name FROM part_config WHERE has_pmax = 1 ORDER BY table_schema, table_name;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;
  -- an error that propagates must not leave partman_q prepared in the caller's session
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    BEGIN
      -- 1243: unknown prepared statement (nothing was prepared)
      DECLARE CONTINUE HANDLER FOR 1243 BEGIN END;
      DEALLOCATE PREPARE partman_q;
    END;
    RESIGNAL;
  END;

  IF p_exact_count IS NOT NULL AND p_exact_count NOT IN (0, 1) THEN
    CALL _fail('exact_count must be 0, 1 or NULL');
  END IF;

  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    table_schema VARCHAR(64) NOT NULL,
    table_name   VARCHAR(64) NOT NULL,
    row_count    BIGINT UNSIGNED NOT NULL
  );

  OPEN cur;
  tables: LOOP
    FETCH cur INTO v_schema, v_table;
    IF v_done THEN
      LEAVE tables;
    END IF;
    SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table));
    SET @partman_flag = 0;
    SET v_failed = FALSE;
    BEGIN
      -- table gone (1146), schema gone (1049), no pmax partition (1735), not partitioned (1747): nothing to report.
      -- Any other error (lock timeout, deadlock, privileges) is not caught and propagates.
      DECLARE CONTINUE HANDLER FOR 1146 BEGIN SET @partman_flag = 0; SET v_failed = TRUE; END;
      DECLARE CONTINUE HANDLER FOR 1049 BEGIN SET @partman_flag = 0; SET v_failed = TRUE; END;
      DECLARE CONTINUE HANDLER FOR 1735 BEGIN SET @partman_flag = 0; SET v_failed = TRUE; END;
      DECLARE CONTINUE HANDLER FOR 1747 BEGIN SET @partman_flag = 0; SET v_failed = TRUE; END;
      IF COALESCE(p_exact_count, 0) <> 0 THEN
        SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_flag FROM ', v_fq, ' PARTITION (pmax)');
      ELSE
        SET @partman_q = CONCAT('SELECT EXISTS (SELECT 1 FROM ', v_fq, ' PARTITION (pmax) LIMIT 1) INTO @partman_flag');
      END IF;
      PREPARE partman_q FROM @partman_q;
      IF NOT v_failed THEN
        EXECUTE partman_q;
        -- also after an EXECUTE that failed with a caught error
        DEALLOCATE PREPARE partman_q;
      END IF;
    END;
    IF @partman_flag > 0 THEN
      INSERT INTO partman_result VALUES (v_schema, v_table, @partman_flag);
    END IF;
  END LOOP;
  CLOSE cur;
  CALL _emit_result('table_schema, table_name');
END$$

DELIMITER ;
