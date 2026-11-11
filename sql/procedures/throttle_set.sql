DROP PROCEDURE IF EXISTS throttle_set;

DELIMITER $$

-- Turn the external throttle flag on: partition_data_proc and undo_partition_proc pause before each batch while it is
-- on (see option max_wait there). Meant for whatever watches the async replicas, such as a cron script or an
-- orchestrator hook (bin/throttle_on_replica_lag.sh). Calling it again replaces the reason and the expiry.
--   p_reason   why, shown in part_log as 'paused: throttled: <reason> for <n> s, run stopped'; not empty
--   p_seconds  the flag expires that many seconds from now (1 to 31536000), so a watcher that dies cannot block
--              moves forever; NULL = until throttle_clear
-- Raises an error for an empty reason or a p_seconds outside the range.
CREATE PROCEDURE throttle_set(IN p_reason VARCHAR(255), IN p_seconds INT)
BEGIN
  IF p_reason IS NULL OR TRIM(p_reason) = '' THEN
    CALL _fail('throttle_set needs a reason');
  END IF;
  IF p_seconds IS NOT NULL AND (p_seconds < 1 OR p_seconds > 31536000) THEN
    CALL _fail('throttle_set seconds must be from 1 to 31536000 or NULL');
  END IF;
  -- VALUES() is kept on purpose: it works on MySQL 8.0/8.4 (deprecated since 8.0.20) and on MariaDB, which has no row alias
  INSERT INTO part_throttle (id, reason, set_at, expires_at, set_by)
  VALUES (1, p_reason, UTC_TIMESTAMP(), IF(p_seconds IS NULL, NULL, UTC_TIMESTAMP() + INTERVAL p_seconds SECOND),
          LEFT(USER(), 128))
  ON DUPLICATE KEY UPDATE reason = VALUES(reason), set_at = VALUES(set_at), expires_at = VALUES(expires_at),
                          set_by = VALUES(set_by);
END$$

DELIMITER ;
