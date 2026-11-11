DROP FUNCTION IF EXISTS throttle_status;

DELIMITER $$

-- State of the external throttle flag as one line of text:
--   'off'                                  no row in part_throttle
--   'off (expired: <reason>)'              a row whose expires_at has passed; it counts as off and stays until the next
--                                          throttle_set or throttle_clear replaces it
--   'on: <reason>'                         on until throttle_clear
--   'on: <reason>, until <time> UTC'       on until that time (UTC_TIMESTAMP())
CREATE FUNCTION throttle_status() RETURNS VARCHAR(300)
  READS SQL DATA
RETURN COALESCE(
  (SELECT CASE WHEN expires_at IS NULL THEN CONCAT('on: ', reason)
               WHEN expires_at > UTC_TIMESTAMP() THEN CONCAT('on: ', reason, ', until ', expires_at, ' UTC')
               ELSE CONCAT('off (expired: ', reason, ')') END
     FROM part_throttle ORDER BY set_at DESC LIMIT 1),
  'off')$$

DELIMITER ;
