DROP PROCEDURE IF EXISTS _load_wait;

DELIMITER $$

-- Pause while the load is over a limit (see _load_check): re-check every second. p_reason is NULL when the load is
-- fine, or became fine within p_max_wait seconds; otherwise the load is still over a limit after p_max_wait seconds
-- of pausing and p_reason is e.g. 'Threads_running 12 > 5 for 60 s'. p_max_wait 0 never sleeps.
CREATE PROCEDURE _load_wait(IN p_max_threads INT, IN p_max_history BIGINT, IN p_max_applier BIGINT, IN p_max_wait INT, OUT p_reason VARCHAR(255))
BEGIN
  DECLARE v_reason VARCHAR(255);
  DECLARE v_waited INT DEFAULT 0;

  SET p_reason = NULL;
  pause: LOOP
    CALL _load_check(p_max_threads, p_max_history, p_max_applier, v_reason);
    IF v_reason IS NULL THEN
      LEAVE pause;
    END IF;
    IF v_waited >= p_max_wait THEN
      SET p_reason = CONCAT(v_reason, ' for ', v_waited, ' s');
      LEAVE pause;
    END IF;
    DO SLEEP(1);
    SET v_waited = v_waited + 1;
  END LOOP;
END$$

DELIMITER ;
