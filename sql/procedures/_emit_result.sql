DROP PROCEDURE IF EXISTS _emit_result;

DELIMITER $$

-- Send session temporary table partman_result to the client, unless the session variable
-- @partman_quiet is 1 (tests and callers that only read the table). p_order is an ORDER BY list or NULL.
CREATE PROCEDURE _emit_result(IN p_order VARCHAR(100))
BEGIN
  IF COALESCE(@partman_quiet, 0) = 0 THEN
    SET @partman_q = CONCAT('SELECT * FROM partman.partman_result',
                            IF(p_order IS NULL, '', CONCAT(' ORDER BY ', p_order)));
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
  END IF;
END$$

DELIMITER ;
