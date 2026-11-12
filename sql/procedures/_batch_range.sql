DROP PROCEDURE IF EXISTS _batch_range;

DELIMITER $$

-- Find the next batch of a keyset-paged move: the rows of p_from after p_lower (a key, see _pk_columns; NULL =
-- from the start) up to the key p_size rows further on, or up to the last key when fewer rows remain.
--   p_from       FROM clause text: `schema`.`table` [PARTITION (`p`)]
--   p_order      'ASC' pages by increasing key, 'DESC' by decreasing key (rows with a smaller key come next)
--   p_ctrl_expr  aggregate over the control column, e.g. MAX(`created_at`) or HEX(MAX(`id`)); NULL = skip
--   p_where      predicate selecting the batch (NULL when no rows remain)
--   p_upper      key of the last row of the batch in paging order (NULL when no rows remain)
--   p_ctrl_max   p_ctrl_expr evaluated on the batch, as text
CREATE PROCEDURE _batch_range(IN p_from TEXT, IN p_pk TEXT, IN p_desc TEXT, IN p_arr TEXT, IN p_isnum VARCHAR(64),
                              IN p_order VARCHAR(4), IN p_lower JSON, IN p_size BIGINT, IN p_ctrl_expr TEXT,
                              OUT p_where TEXT, OUT p_upper JSON, OUT p_ctrl_max VARCHAR(64))
BEGIN
  DECLARE v_lo, v_lit, v_hi, v_filter TEXT DEFAULT '';
  DECLARE v_fwd, v_back TEXT;
  DECLARE v_lop, v_hop VARCHAR(2);

  IF p_size IS NULL OR p_size < 1 THEN
    CALL _fail('batch size must be at least 1');
  END IF;

  IF p_order = 'DESC' THEN
    SET v_fwd = p_desc, v_back = p_pk, v_lop = '<', v_hop = '>=';
  ELSE
    SET v_fwd = p_pk, v_back = p_desc, v_lop = '>', v_hop = '<=';
  END IF;

  SET p_where = NULL, p_upper = NULL, p_ctrl_max = NULL;
  IF p_lower IS NOT NULL THEN
    CALL _key_literals(p_lower, p_isnum, v_lit);
    SET v_lo = CONCAT('(', p_pk, ') ', v_lop, ' (', v_lit, ')'), v_filter = CONCAT(' WHERE ', v_lo);
  END IF;

  -- the key p_size rows on; none when fewer remain, then the last key
  SET @partman_k = NULL;
  SET @partman_q = CONCAT('SELECT ', p_arr, ' INTO @partman_k FROM ', p_from, v_filter,
                          ' ORDER BY ', v_fwd, ' LIMIT 1 OFFSET ', p_size - 1);
  PREPARE partman_q FROM @partman_q;
  EXECUTE partman_q;
  DEALLOCATE PREPARE partman_q;
  IF @partman_k IS NULL THEN
    SET @partman_q = CONCAT('SELECT ', p_arr, ' INTO @partman_k FROM ', p_from, v_filter,
                            ' ORDER BY ', v_back, ' LIMIT 1');
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
  END IF;

  IF @partman_k IS NOT NULL THEN
    SET p_upper = JSON_EXTRACT(@partman_k, '$');
    CALL _key_literals(p_upper, p_isnum, v_lit);
    SET v_hi = CONCAT('(', p_pk, ') ', v_hop, ' (', v_lit, ')');
    SET p_where = IF(v_lo = '', v_hi, CONCAT(v_lo, ' AND ', v_hi));
    IF p_ctrl_expr IS NOT NULL THEN
      SET @partman_cmax = NULL;
      SET @partman_q = CONCAT('SELECT ', p_ctrl_expr, ' INTO @partman_cmax FROM ', p_from, ' WHERE ', p_where);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      SET p_ctrl_max = CAST(@partman_cmax AS CHAR);
    END IF;
  END IF;
END$$

DELIMITER ;
