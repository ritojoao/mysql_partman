DROP PROCEDURE IF EXISTS _batch_copy;

DELIMITER $$

-- Copy the batch selected by p_where (see _batch_range) from p_from into p_tgt and, with p_delete, delete it
-- from p_from. The caller owns the transaction. Raises an error when the delete removes another number of
-- rows than the insert copied (the source changed under the batch). With p_delete the SELECT locks the rows it
-- reads (FOR UPDATE): under READ COMMITTED it would not, and an UPDATE committed before the DELETE would be lost.
CREATE PROCEDURE _batch_copy(IN p_from TEXT, IN p_tgt TEXT, IN p_cols TEXT, IN p_pk TEXT, IN p_where TEXT,
                             IN p_delete BOOL, OUT p_rows BIGINT)
BEGIN
  DECLARE v_deleted BIGINT;

  SET @partman_q = CONCAT('INSERT INTO ', p_tgt, ' (', p_cols, ') SELECT ', p_cols, ' FROM ', p_from,
                          ' WHERE ', p_where, ' ORDER BY ', p_pk,
                          IF(p_delete, ' FOR UPDATE', ''));
  PREPARE partman_q FROM @partman_q;
  EXECUTE partman_q;
  SET p_rows = ROW_COUNT();
  DEALLOCATE PREPARE partman_q;
  IF p_delete THEN
    SET @partman_q = CONCAT('DELETE FROM ', p_from, ' WHERE ', p_where);
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    SET v_deleted = ROW_COUNT();
    DEALLOCATE PREPARE partman_q;
    IF v_deleted <> p_rows THEN
      CALL _fail(CONCAT('batch copied ', p_rows, ' rows but deleted ', v_deleted, '; source changed, rolled back'));
    END IF;
  END IF;
END$$

DELIMITER ;
