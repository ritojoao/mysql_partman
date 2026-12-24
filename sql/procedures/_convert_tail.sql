DROP PROCEDURE IF EXISTS _convert_tail;

DELIMITER $$

-- Behind convert_cutover: copy the rows of the source table that the target lacks, in batches of p_batch rows by key.
-- Rows from p_wm (inclusive) up, by p_key (NULL = from the start); a row counts as present when p_join holds
-- for some row n of the target and the row o of the source (n.`id` = o.`id` AND ...). So the copy is idempotent:
-- run again it copies nothing, and one that stopped halfway is finished by the next run. p_rows = rows inserted.
-- p_wm is a SQL literal (_convert_maxkey). The columns are listed by name (_move_columns): INVISIBLE ones are carried,
-- generated ones are computed by the target. A batch ends on a value of p_key, so it holds every row of that value.
-- The caller owns the transaction mode; every batch is its own statement.
CREATE PROCEDURE _convert_tail(IN p_ss VARCHAR(64), IN p_st VARCHAR(64), IN p_ds VARCHAR(64), IN p_dt VARCHAR(64),
                               IN p_key VARCHAR(64), IN p_join TEXT, IN p_wm TEXT, IN p_batch BIGINT,
                               OUT p_rows BIGINT)
BEGIN
  DECLARE v_src, v_dst VARCHAR(140);
  DECLARE v_cur, v_hi TEXT DEFAULT NULL;
  DECLARE v_lo TEXT;
  DECLARE v_first BOOL DEFAULT TRUE;
  DECLARE v_rows BIGINT;
  DECLARE v_cols TEXT;

  SET p_rows = 0, v_cur = p_wm,
      v_src = CONCAT(_qi(p_ss), '.', _qi(p_st)), v_dst = CONCAT(_qi(p_ds), '.', _qi(p_dt));
  CALL _move_columns(p_ss, p_st, p_ds, p_dt, NULL, v_cols);
  batches: LOOP
    SET v_lo = IF(v_cur IS NULL, '', CONCAT(' AND o.', _qi(p_key), IF(v_first, ' >= ', ' > '), v_cur));
    CALL _convert_maxkey(p_ss, p_st, p_key, CONCAT('(SELECT o.', _qi(p_key), ' FROM ', v_src, ' o WHERE 1 = 1', v_lo,
                         ' ORDER BY o.', _qi(p_key), ' LIMIT ', p_batch, ') x'), v_hi);
    IF v_hi IS NULL THEN
      LEAVE batches;
    END IF;
    SET @partman_ct_sql = CONCAT('INSERT INTO ', v_dst, ' (', v_cols, ') SELECT ', v_cols, ' FROM ', v_src,
                                 ' o WHERE 1 = 1', v_lo, ' AND o.', _qi(p_key), ' <= ', v_hi,
                                 ' AND NOT EXISTS (SELECT 1 FROM ', v_dst, ' n WHERE ', p_join, ')');
    PREPARE partman_ct FROM @partman_ct_sql;
    EXECUTE partman_ct;
    SET v_rows = ROW_COUNT();
    DEALLOCATE PREPARE partman_ct;
    SET p_rows = p_rows + v_rows, v_cur = v_hi, v_first = FALSE;
  END LOOP;
  SET @partman_ct_sql = NULL;
END$$

DELIMITER ;
