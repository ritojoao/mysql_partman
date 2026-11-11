DROP FUNCTION IF EXISTS _throttle_reason;

DELIMITER $$

-- Reason of the external throttle flag while it is on, or NULL when it is off: no row in part_throttle, or a row whose
-- expires_at has passed (UTC_TIMESTAMP(), as throttle_set writes it), so a watcher that died cannot block moves forever.
CREATE FUNCTION _throttle_reason() RETURNS VARCHAR(255)
  READS SQL DATA
RETURN (SELECT reason FROM part_throttle
         WHERE expires_at IS NULL OR expires_at > UTC_TIMESTAMP()
         ORDER BY set_at DESC LIMIT 1)$$

DELIMITER ;
