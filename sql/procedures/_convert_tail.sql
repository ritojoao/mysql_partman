DROP PROCEDURE IF EXISTS _convert_tail;

DELIMITER $$

-- Behind convert_cutover (_convert_swap): copy the rows written to the source table that the target never had. First
-- the keys to copy go to the temporary table partman_tail_todo: the rows o of the source that hold p_from and whose
-- key is not in partman_tail_keys k (p_kjoin), the keys the target held before it took traffic. So a row deleted from
-- the target since then is not inserted again. Then they are copied in batches of p_batch rows. A row counts as
-- present when p_join holds for some row n of the target and the row o of the source (n.`id` = o.`id` AND ...), so
-- a copied row is never duplicated. p_pk and p_opk list the primary key columns, plain and as o.`col`; p_rows = rows
-- inserted. The columns are listed by name (_move_columns): INVISIBLE ones are carried, generated ones are computed
-- by the target. The caller owns the transaction mode; every batch is its own statement.
CREATE PROCEDURE _convert_tail(IN p_ss VARCHAR(64), IN p_st VARCHAR(64), IN p_ds VARCHAR(64), IN p_dt VARCHAR(64),
                               IN p_pk TEXT, IN p_opk TEXT, IN p_from TEXT, IN p_kjoin TEXT, IN p_join TEXT,
                               IN p_batch BIGINT, OUT p_rows BIGINT)
BEGIN
  DECLARE v_src, v_dst VARCHAR(140);
  DECLARE v_lo, v_max BIGINT UNSIGNED DEFAULT 1;
  DECLARE v_rows BIGINT;
  DECLARE v_cols TEXT;

  SET p_rows = 0,
      v_src = CONCAT(_qi(p_ss), '.', _qi(p_st)), v_dst = CONCAT(_qi(p_ds), '.', _qi(p_dt));
  CALL _move_columns(p_ss, p_st, p_ds, p_dt, NULL, v_cols);
  DROP TEMPORARY TABLE IF EXISTS partman_tail_todo;
  SET @partman_ct_sql = CONCAT('CREATE TEMPORARY TABLE partman_tail_todo (partman_seq BIGINT UNSIGNED NOT NULL AUTO_INCREMENT ',
                               'PRIMARY KEY) ENGINE=InnoDB AS SELECT ', p_pk, ' FROM ', v_src, ' LIMIT 0');
  PREPARE partman_ct FROM @partman_ct_sql;
  EXECUTE partman_ct;
  DEALLOCATE PREPARE partman_ct;
  SET @partman_ct_sql = CONCAT('INSERT INTO partman_tail_todo (', p_pk, ') SELECT ', p_opk, ' FROM ', v_src, ' o WHERE ', p_from,
                               ' AND NOT EXISTS (SELECT 1 FROM partman_tail_keys k WHERE ', p_kjoin, ') ORDER BY ', p_opk);
  PREPARE partman_ct FROM @partman_ct_sql;
  EXECUTE partman_ct;
  DEALLOCATE PREPARE partman_ct;
  SELECT COALESCE(MAX(partman_seq), 0) INTO v_max FROM partman_tail_todo;
  WHILE v_lo <= v_max DO
    SET @partman_ct_sql = CONCAT('INSERT INTO ', v_dst, ' (', v_cols, ') SELECT ', v_cols, ' FROM partman_tail_todo JOIN ', v_src,
                                 ' o USING (', p_pk, ') WHERE partman_seq >= ', v_lo, ' AND partman_seq < ', v_lo + p_batch,
                                 ' AND NOT EXISTS (SELECT 1 FROM ', v_dst, ' n WHERE ', p_join, ')');
    PREPARE partman_ct FROM @partman_ct_sql;
    EXECUTE partman_ct;
    SET v_rows = ROW_COUNT();
    DEALLOCATE PREPARE partman_ct;
    SET p_rows = p_rows + v_rows, v_lo = v_lo + p_batch;
  END WHILE;
  DROP TEMPORARY TABLE partman_tail_todo;
  SET @partman_ct_sql = NULL;
END$$

DELIMITER ;
