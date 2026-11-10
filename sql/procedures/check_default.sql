DROP PROCEDURE IF EXISTS check_default;

DELIMITER $$

-- Managed tables that have rows in pmax (the catch-all partition), as a result set and in
-- partman.partman_result: table_schema, table_name, row_count. An empty result means every table is clean.
--   p_exact_count  0 or NULL = existence only: a LIMIT 1 probe, row_count is 1 (cheap on any size)
--                  1 = exact COUNT(*) of pmax (reads all of its rows)
-- A table configured without a pmax partition (has_pmax = 0, option "pmax": false, LIST layouts), or one
-- that no longer exists, is not reported.
CREATE PROCEDURE check_default(IN p_exact_count TINYINT)
BEGIN
  DECLARE v_done BOOL DEFAULT FALSE;
  DECLARE v_schema, v_table VARCHAR(64);
  DECLARE v_fq TEXT;
  DECLARE cur CURSOR FOR SELECT table_schema, table_name FROM part_config WHERE has_pmax = 1 ORDER BY table_schema, table_name;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;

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
    BEGIN
      -- no pmax partition, table gone: nothing to report
      DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET @partman_flag = 0;
      IF COALESCE(p_exact_count, 0) <> 0 THEN
        SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_flag FROM ', v_fq, ' PARTITION (pmax)');
      ELSE
        SET @partman_q = CONCAT('SELECT EXISTS (SELECT 1 FROM ', v_fq, ' PARTITION (pmax) LIMIT 1) INTO @partman_flag');
      END IF;
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
    END;
    IF @partman_flag > 0 THEN
      INSERT INTO partman_result VALUES (v_schema, v_table, @partman_flag);
    END IF;
  END LOOP;
  CLOSE cur;
  CALL _emit_result('table_schema, table_name');
END$$

DELIMITER ;
