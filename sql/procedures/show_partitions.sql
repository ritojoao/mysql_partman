DROP PROCEDURE IF EXISTS show_partitions;

DELIMITER $$

-- One row per partition of a managed table, pmax included (is_pmax = 1), as a result set and in the session
-- temporary table partman.partman_result:
--   position, partition_name, lower_bound, upper_bound, table_rows, data_bytes, index_bytes, is_current, is_pmax
-- Bounds are text: date-times for a time table (a date alone for a DATE column; TIMESTAMP tables in the
-- time zone of the table, epoch tables in UTC), integers for an id table. The
-- first partition has no lower bound and pmax no upper bound (NULL). table_rows and the sizes are statistics.
-- is_current: the partition that holds the current time (time) or the highest id (id; the first partition when empty).
--   p_order  'ASC' (default) or 'DESC', by position
CREATE PROCEDURE show_partitions(IN p_table VARCHAR(261), IN p_order VARCHAR(16))
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
  DECLARE v_order VARCHAR(16) DEFAULT UPPER(COALESCE(p_order, 'ASC'));
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    CALL _tz_leave(v_old_tz);
    RESIGNAL;
  END;

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  IF v_order NOT IN ('ASC', 'DESC') THEN
    CALL _fail('order must be ''ASC'' or ''DESC''');
  END IF;
  CALL _tz_enter(v_id);
  CALL _bounds(v_id, 1);
  CALL _tz_leave(v_old_tz);
  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    `position`     INT NOT NULL,
    partition_name VARCHAR(64) NOT NULL,
    lower_bound    VARCHAR(40) NULL,
    upper_bound    VARCHAR(40) NULL,
    table_rows     BIGINT UNSIGNED NULL,
    data_bytes     BIGINT UNSIGNED NULL,
    index_bytes    BIGINT UNSIGNED NULL,
    is_current     TINYINT NOT NULL,
    is_pmax        TINYINT NOT NULL
  );
  INSERT INTO partman_result
  SELECT pos, name, lower_text, upper_text, table_rows, data_bytes, index_bytes, is_current, is_pmax
    FROM _partition_bounds ORDER BY IF(v_order = 'DESC', -pos, pos);
  CALL _emit_result(CONCAT('`position` ', v_order));
END$$

DELIMITER ;
