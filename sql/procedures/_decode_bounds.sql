DROP PROCEDURE IF EXISTS _decode_bounds;

DELIMITER $$

-- Read the bounds of every partition of managed table p_id into the session temporary table
-- _partition_decoded (recreated on each call), one row per partition:
--   pos         PARTITION_ORDINAL_POSITION
--   name        PARTITION_NAME
--   bound_desc  PARTITION_DESCRIPTION as stored ('MAXVALUE' for pmax)
--   upper_t     time tables: the upper bound as an instant, by _bound_to_time; NULL for pmax and for id tables.
--               Local time (session time zone, which the caller sets with _tz_enter) or UTC, as _bound_to_time says.
--               Method range_columns_custom: UTC, by the user function part_config.time_decoder, one partition at
--               a time (_decode_value_by).
--   table_rows, data_bytes, index_bytes  statistics (estimates) summed over subpartitions, from the same read
--               of information_schema as the bounds, so a partition cannot have a bound without its statistics.
--               A caller that wants them fresh sets information_schema_stats_expiry = 0 first (_bounds does).
-- This is the one place that decodes bound text: _bounds, _retention_apply and _maintain_core read the table
-- instead of calling _bound_to_time inside queries on information_schema. The table is a session table: it
-- cannot be read twice in one query, and a stored function cannot open it.
CREATE PROCEDURE _decode_bounds(IN p_id INT UNSIGNED)
BEGIN
  DECLARE v_schema, v_table VARCHAR(64);
  DECLARE v_ptype VARCHAR(8);
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch VARCHAR(16);
  DECLARE v_dec VARCHAR(140);
  DECLARE v_desc VARCHAR(64);
  DECLARE v_pos, v_next INT;
  DECLARE v_t DATETIME;

  SELECT table_schema, table_name, partition_type, partition_method, epoch
    INTO v_schema, v_table, v_ptype, v_pm, v_epoch
    FROM part_config WHERE id = p_id;
  IF v_schema IS NULL THEN
    CALL _fail(CONCAT('not managed: configuration id ', COALESCE(p_id, 'NULL')));
  END IF;

  DROP TEMPORARY TABLE IF EXISTS _partition_decoded;
  CREATE TEMPORARY TABLE _partition_decoded (
    pos        INT NOT NULL PRIMARY KEY,
    name       VARCHAR(64) CHARACTER SET utf8mb4 NOT NULL,
    bound_desc TEXT NULL,
    upper_t    DATETIME NULL,
    table_rows  BIGINT UNSIGNED NULL,
    data_bytes  BIGINT UNSIGNED NULL,
    index_bytes BIGINT UNSIGNED NULL
  );

  -- one row per partition: with subpartitions information_schema has one per subpartition
  -- CASE keeps _bound_to_time off other tables' rows, where a CAST can be an error in strict mode
  INSERT INTO _partition_decoded (pos, name, bound_desc, upper_t, table_rows, data_bytes, index_bytes)
  SELECT PARTITION_ORDINAL_POSITION, PARTITION_NAME, MAX(PARTITION_DESCRIPTION),
         MAX(CASE WHEN v_ptype = 'time' AND TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                       AND PARTITION_DESCRIPTION <> 'MAXVALUE'
                       AND v_pm <> 'range_columns_custom'
                  THEN _bound_to_time(PARTITION_DESCRIPTION, v_pm, v_epoch, NULL) END),
         SUM(TABLE_ROWS), SUM(DATA_LENGTH), SUM(INDEX_LENGTH)
    FROM information_schema.PARTITIONS
   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
   GROUP BY PARTITION_ORDINAL_POSITION, PARTITION_NAME;

  -- custom encoder: the user function cannot be called inside a query by name, so decode one partition at a time
  -- through _decode_value_by (dynamic SQL) and write the instant back. Text bounds lose their outer quotes first.
  IF v_pm = 'range_columns_custom' THEN
    SELECT time_decoder INTO v_dec FROM part_config WHERE id = p_id;
    SET v_pos = 0;
    decode_loop: LOOP
      SET v_next = NULL;
      SELECT MIN(pos) INTO v_next FROM _partition_decoded WHERE pos > v_pos AND bound_desc <> 'MAXVALUE';
      IF v_next IS NULL THEN
        LEAVE decode_loop;
      END IF;
      SET v_pos = v_next;
      SELECT bound_desc INTO v_desc FROM _partition_decoded WHERE pos = v_pos;
      IF LEFT(v_desc, 1) = '''' THEN
        SET v_desc = SUBSTRING(v_desc, 2, CHAR_LENGTH(v_desc) - 2);
      END IF;
      CALL _decode_value_by(v_pm, v_epoch, v_dec, v_desc, v_t);
      UPDATE _partition_decoded SET upper_t = v_t WHERE pos = v_pos;
    END LOOP;
  END IF;
END$$

DELIMITER ;
