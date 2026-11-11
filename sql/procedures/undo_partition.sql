DROP PROCEDURE IF EXISTS undo_partition;

DELIMITER $$

-- Take the partitioning off a managed table: ALTER TABLE ... REMOVE PARTITIONING, one blocking copy of the
-- whole table (use undo_partition_proc for a big one). The table stays, with all its rows.
-- Deletes the part_config row unless p_keep_config = 1 (then the row stays, for a table that is partitioned
-- again by hand). Logged as undo. Refused while partition_data_proc or undo_partition_proc is unfinished.
CREATE PROCEDURE undo_partition(IN p_table VARCHAR(261), IN p_keep_config TINYINT)
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_schema, v_name VARCHAR(64);
  DECLARE v_pd, v_undo TINYINT;
  DECLARE v_lwt, v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_ok BOOL;
  DECLARE v_msg TEXT;
  -- a statement that fails (a part_log insert refused) must not leave the table's lock_wait_timeout
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET SESSION lock_wait_timeout = v_old_lwt;
    RESIGNAL;
  END;

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  SET @partman_run_id = NULL;
  SELECT table_schema, table_name, lock_wait_timeout, partition_data_in_progress, undo_in_progress
    INTO v_schema, v_name, v_lwt, v_pd, v_undo
    FROM part_config WHERE id = v_id;
  IF v_pd OR v_undo THEN
    CALL _fail('partition_data_proc or undo_partition_proc has not finished on this table');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.PARTITIONS
                  WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_name AND PARTITION_NAME IS NOT NULL) THEN
    CALL _fail(CONCAT('table is not partitioned: ', p_table));
  END IF;

  SET SESSION lock_wait_timeout = v_lwt;
  CALL _exec(v_id, 'undo', CONCAT('ALTER TABLE ', _qi(v_schema), '.', _qi(v_name), ' REMOVE PARTITIONING'),
             FALSE, v_ok, v_msg);
  SET SESSION lock_wait_timeout = v_old_lwt;
  IF NOT v_ok THEN
    CALL _fail(v_msg);
  END IF;
  IF COALESCE(p_keep_config, 0) = 1 THEN
    CALL _log(v_id, 'undo', 'ok', NULL, 'partitioning removed; part_config row kept');
  ELSE
    CALL _log(v_id, 'undo', 'ok', NULL, 'partitioning removed; removed from part_config');
    DELETE FROM part_config WHERE id = v_id;
  END IF;
END$$

DELIMITER ;
