DROP PROCEDURE IF EXISTS _bounds;

DELIMITER $$

-- Decode every partition of managed table p_id into the session temporary table _partition_bounds
-- (recreated on each call):
--   pos, name, is_pmax (upper bound MAXVALUE)
--   lower_t, upper_t (time tables) and lower_i, upper_i (id tables); the lower bound of a partition is the
--   upper bound of the one before it, NULL for the first; the upper bound of pmax is NULL.
--   list_columns (one id per partition): lower_i is the value and upper_i the value + 1
--   lower_t/upper_t come from _decode_bounds (_bound_to_time): local time (session time zone, which the caller sets to the
--   table's with _tz_enter) for range_columns, range_unix_timestamp, range_to_days, range_to_seconds and range_year,
--   UTC for range_int_epoch, range_columns_uuid7, range_columns_uuid1 and range_columns_uuid7_text
--   lower_text, upper_text: the same bounds as text, dates for a DATE column, date-times for every other
--   time table (also TIMESTAMP and epoch tables, not their integers), integers for id
--   table_rows, data_bytes, index_bytes: statistics (estimates), read with information_schema_stats_expiry = 0
--   is_current: time = holds the current time (pmax when it is past the last bound); id = holds the highest id,
--   found by probing partitions from the last one down for a row (first partition when the table is empty)
CREATE PROCEDURE _bounds(IN p_id INT UNSIGNED)
BEGIN
  DECLARE v_schema, v_table, v_name VARCHAR(64);
  DECLARE v_ctype VARCHAR(16);
  DECLARE v_ptype VARCHAR(8);
  DECLARE v_pm VARCHAR(32);
  DECLARE v_now DATETIME;
  DECLARE v_fmt VARCHAR(32);
  DECLARE v_pos, v_cur INT;
  DECLARE v_fq TEXT;
  -- information_schema_stats_expiry is MySQL 8 only; NULL = not read (MariaDB, or nothing to restore yet)
  DECLARE v_old_exp BIGINT DEFAULT NULL;
  -- a failure must not leave the caller's session with statistics caching off
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF v_old_exp IS NOT NULL THEN
      SET @partman_q = CONCAT('SET SESSION information_schema_stats_expiry = ', v_old_exp);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
    END IF;
    RESIGNAL;
  END;

  SELECT table_schema, table_name, control_type, partition_type, partition_method
    INTO v_schema, v_table, v_ctype, v_ptype, v_pm
    FROM part_config WHERE id = p_id;
  IF v_schema IS NULL THEN
    CALL _fail(CONCAT('not managed: configuration id ', COALESCE(p_id, 'NULL')));
  END IF;
  SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table)), v_now = _time_now(v_pm);
  SET v_fmt = IF(v_ctype = 'date', '%Y-%m-%d', '%Y-%m-%d %H:%i:%s');

  DROP TEMPORARY TABLE IF EXISTS _partition_bounds;
  CREATE TEMPORARY TABLE _partition_bounds (
    pos         INT NOT NULL PRIMARY KEY,
    name        VARCHAR(64) NOT NULL,
    is_pmax     TINYINT NOT NULL DEFAULT 0,
    lower_t     DATETIME NULL,
    upper_t     DATETIME NULL,
    lower_u     BIGINT NULL,
    upper_u     BIGINT NULL,
    lower_i     BIGINT NULL,
    upper_i     BIGINT NULL,
    lower_text  VARCHAR(40) NULL,
    upper_text  VARCHAR(40) NULL,
    table_rows  BIGINT UNSIGNED NULL,
    data_bytes  BIGINT UNSIGNED NULL,
    index_bytes BIGINT UNSIGNED NULL,
    is_current  TINYINT NOT NULL DEFAULT 0
  );

  -- the bounds are decoded by _decode_bounds into _partition_decoded; this procedure adds the statistics, the
  -- neighbouring bounds and the current partition
  CALL _decode_bounds(p_id);

  IF _server_flavor() = 'mysql' THEN
    SET @partman_q = 'SELECT @@SESSION.information_schema_stats_expiry INTO @partman_v';
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
    SET v_old_exp = @partman_v;
    SET @partman_q = 'SET SESSION information_schema_stats_expiry = 0';
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
  END IF;
  IF v_ptype = 'time' THEN
    -- bounds come from _partition_decoded; information_schema is read here only for the statistics
    INSERT INTO _partition_bounds (pos, name, is_pmax, lower_t, upper_t, lower_u, upper_u, table_rows, data_bytes, index_bytes)
    SELECT x.pos, x.name, x.is_pmax, LAG(x.upper_t) OVER (ORDER BY x.pos), x.upper_t,
           LAG(x.upper_u) OVER (ORDER BY x.pos), x.upper_u, x.nrows, x.dbytes, x.ibytes
      FROM (SELECT d.pos AS pos, d.name AS name, IF(d.bound_desc = 'MAXVALUE', 1, 0) AS is_pmax, d.upper_t AS upper_t,
                   CASE WHEN v_pm = 'range_unix_timestamp' AND d.bound_desc <> 'MAXVALUE'
                        THEN CAST(d.bound_desc AS SIGNED) END AS upper_u,
                   s.nrows AS nrows, s.dbytes AS dbytes, s.ibytes AS ibytes
              FROM _partition_decoded AS d
              JOIN (SELECT PARTITION_ORDINAL_POSITION AS pos, SUM(TABLE_ROWS) AS nrows,
                           SUM(DATA_LENGTH) AS dbytes, SUM(INDEX_LENGTH) AS ibytes
                      FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
                     GROUP BY PARTITION_ORDINAL_POSITION) AS s ON s.pos = d.pos) AS x;
    UPDATE _partition_bounds
       SET lower_text = DATE_FORMAT(lower_t, v_fmt), upper_text = DATE_FORMAT(upper_t, v_fmt),
           is_current = (lower_t IS NULL OR lower_t <= v_now) AND (upper_t IS NULL OR v_now < upper_t);
  ELSE
    INSERT INTO _partition_bounds (pos, name, is_pmax, lower_i, upper_i, table_rows, data_bytes, index_bytes)
    SELECT x.pos, x.name, x.is_pmax, IF(v_pm = 'list_columns', x.upper_i, LAG(x.upper_i) OVER (ORDER BY x.pos)),
           IF(v_pm = 'list_columns', x.upper_i + 1, x.upper_i), x.nrows, x.dbytes, x.ibytes
      FROM (SELECT d.pos AS pos, d.name AS name, IF(d.bound_desc = 'MAXVALUE', 1, 0) AS is_pmax,
                   CASE WHEN d.bound_desc <> 'MAXVALUE' THEN CAST(d.bound_desc AS SIGNED) END AS upper_i,
                   s.nrows AS nrows, s.dbytes AS dbytes, s.ibytes AS ibytes
              FROM _partition_decoded AS d
              JOIN (SELECT PARTITION_ORDINAL_POSITION AS pos, SUM(TABLE_ROWS) AS nrows,
                           SUM(DATA_LENGTH) AS dbytes, SUM(INDEX_LENGTH) AS ibytes
                      FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
                     GROUP BY PARTITION_ORDINAL_POSITION) AS s ON s.pos = d.pos) AS x;
    UPDATE _partition_bounds SET lower_text = CAST(lower_i AS CHAR), upper_text = CAST(upper_i AS CHAR);

    SET v_cur = NULL, v_pos = (SELECT MAX(pos) FROM _partition_bounds);
    probe: WHILE v_pos IS NOT NULL AND v_pos >= 1 DO
      SET v_name = (SELECT name FROM _partition_bounds WHERE pos = v_pos);
      SET @partman_flag = 0;
      SET @partman_q = CONCAT('SELECT EXISTS (SELECT 1 FROM ', v_fq, ' PARTITION (', _qi(v_name),
                              ') LIMIT 1) INTO @partman_flag');
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      IF @partman_flag THEN
        SET v_cur = v_pos;
        LEAVE probe;
      END IF;
      SET v_pos = v_pos - 1;
    END WHILE;
    SET v_cur = COALESCE(v_cur, (SELECT MIN(pos) FROM _partition_bounds));
    UPDATE _partition_bounds SET is_current = 1 WHERE pos = v_cur;
  END IF;
  IF v_old_exp IS NOT NULL THEN
    SET @partman_q = CONCAT('SET SESSION information_schema_stats_expiry = ', v_old_exp);
    PREPARE partman_q FROM @partman_q;
    EXECUTE partman_q;
    DEALLOCATE PREPARE partman_q;
  END IF;
END$$

DELIMITER ;
