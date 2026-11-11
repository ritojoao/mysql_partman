DROP PROCEDURE IF EXISTS _encode_time;

DELIMITER $$

-- An instant p_t to the text of a partition bound of managed table p_id (OUT p_txt): what _time_to_bound gives for
-- the method, epoch and control type kept in part_config. NULL for a NULL instant on the methods that return NULL.
-- This is the one place procedures encode bounds, so a later step can add an encoder chosen by name (it needs
-- dynamic SQL, which a function cannot run). It reads the configuration row: a table that is not in part_config yet
-- cannot use it.
CREATE PROCEDURE _encode_time(IN p_id INT UNSIGNED, IN p_t DATETIME, OUT p_txt VARCHAR(40))
BEGIN
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch, v_ctype VARCHAR(16);

  SELECT partition_method, epoch, LEFT(control_type, 16)
    INTO v_pm, v_epoch, v_ctype
    FROM part_config WHERE id = p_id;
  IF v_pm IS NULL THEN
    CALL _fail(CONCAT('not managed: configuration id ', COALESCE(p_id, 'NULL')));
  END IF;

  SET p_txt = _time_to_bound(p_t, v_pm, v_epoch, v_ctype);
END$$

DELIMITER ;
