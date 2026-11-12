DROP PROCEDURE IF EXISTS _maintain_one;

DELIMITER $$

-- Premake, pmax check, retention and analyze for one managed table: _maintain_core, run in the time zone
-- of the table (part_config.time_zone, TIMESTAMP tables). The session time zone, lock_wait_timeout and
-- group_concat_max_len (set by _maintain_core) are restored afterwards, also when the table fails.
-- A table with partition_data_in_progress or undo_in_progress set (partition_data_proc or
-- undo_partition_proc has not finished) is skipped: log row 'skipped', maintenance_last_run untouched.
-- So is a table whose lock partman_data_<id> is held now (a copy that has not set its flag yet): a real run
-- takes the lock with GET_LOCK for the whole table run, a dry run only tests IS_FREE_LOCK.
--   p_analyze  1/0 or NULL = follow analyze_new_partition, then the setting
CREATE PROCEDURE _maintain_one(IN p_id INT UNSIGNED, IN p_analyze TINYINT, IN p_dry_run BOOL)
BEGIN
  DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
  DECLARE v_pd, v_undo TINYINT DEFAULT 0;
  DECLARE v_locked, v_busy TINYINT DEFAULT 0;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
    CALL _tz_leave(v_old_tz);
    IF v_locked THEN
      DO RELEASE_LOCK(CONCAT('partman_data_', p_id));
    END IF;
    RESIGNAL;
  END;

  -- A row that vanished since the caller listed it (config_cleanup, undo_partition) is an error of this table.
  -- Without this test the SELECT ... INTO below raises NOT FOUND, which the cursor handler of _run_maintenance
  -- reads as the end of its loop: the tables after this one would not run.
  IF NOT EXISTS (SELECT 1 FROM part_config WHERE id = p_id) THEN
    CALL _fail(CONCAT('not managed: configuration id ', COALESCE(p_id, 'NULL')));
  END IF;
  SELECT partition_data_in_progress, undo_in_progress INTO v_pd, v_undo FROM part_config WHERE id = p_id;
  IF v_pd OR v_undo THEN
    CALL _log(p_id, 'maintenance', 'skipped', NULL,
              CONCAT('table skipped: ', IF(v_undo, 'undo_partition_proc', 'partition_data_proc'),
                     ' has not finished; run it again to completion'));
  ELSE
    -- A copy takes partman_data_<id> before it sets its flag, so the flag alone can be stale: take the lock too.
    IF p_dry_run THEN
      SET v_busy = IS_FREE_LOCK(CONCAT('partman_data_', p_id)) = 0;
    ELSE
      SET v_locked = COALESCE(GET_LOCK(CONCAT('partman_data_', p_id), 0), 0);
      SET v_busy = NOT v_locked;
    END IF;
    IF v_busy THEN
      CALL _log(p_id, 'maintenance', 'skipped', NULL,
                'table skipped: partition_data_proc or undo_partition_proc is running; will retry on the next run');
    ELSE
      CALL _tz_enter(p_id);
      CALL _maintain_core(p_id, p_analyze, p_dry_run);
      SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
      CALL _tz_leave(v_old_tz);
      IF v_locked THEN
        DO RELEASE_LOCK(CONCAT('partman_data_', p_id));
        SET v_locked = 0;
      END IF;
    END IF;
  END IF;
END$$

DELIMITER ;
