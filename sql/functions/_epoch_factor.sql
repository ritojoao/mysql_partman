DROP FUNCTION IF EXISTS _epoch_factor;

DELIMITER $$

-- Units per second of an epoch: seconds 1, milliseconds 1000, microseconds 1000000, nanoseconds 1000000000.
-- NULL for anything else, including 'none'.
CREATE FUNCTION _epoch_factor(p_epoch VARCHAR(16)) RETURNS BIGINT
  DETERMINISTIC NO SQL
RETURN CASE p_epoch
  WHEN 'seconds'      THEN 1
  WHEN 'milliseconds' THEN 1000
  WHEN 'microseconds' THEN 1000000
  WHEN 'nanoseconds'  THEN 1000000000
END$$

DELIMITER ;
