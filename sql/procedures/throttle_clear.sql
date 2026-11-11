DROP PROCEDURE IF EXISTS throttle_clear;

DELIMITER $$

-- Turn the external throttle flag off: delete its row. Nothing happens when it is already off.
CREATE PROCEDURE throttle_clear()
BEGIN
  DELETE FROM part_throttle;
END$$

DELIMITER ;
