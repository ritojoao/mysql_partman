DROP PROCEDURE IF EXISTS _check_custom_bounds;

DELIMITER $$

-- Check that the bounds of an existing table that is adopted with a custom encoder (method range_columns_custom)
-- are the ones the encoder gives: every bound is decoded with time_decoder and encoded again with time_encoder,
-- and the result must equal PARTITION_DESCRIPTION. This keeps the dump of a table (which stores the two function
-- names) honest: a table that passes can be re-created from its dump with the same bounds.
-- p_id is the configuration row, which must exist. The bounds are read with _decode_bounds, so the session table
-- _partition_decoded holds them afterwards.
CREATE PROCEDURE _check_custom_bounds(IN p_id INT UNSIGNED)
BEGIN
  DECLARE v_pos, v_next INT DEFAULT 0;
  DECLARE v_desc TEXT;
  DECLARE v_t DATETIME;
  DECLARE v_txt VARCHAR(40);

  CALL _decode_bounds(p_id, 0);
  chk_loop: LOOP
    SET v_next = NULL;
    SELECT MIN(pos) INTO v_next FROM _partition_decoded WHERE pos > v_pos AND bound_desc <> 'MAXVALUE';
    IF v_next IS NULL THEN
      LEAVE chk_loop;
    END IF;
    SET v_pos = v_next;
    SELECT bound_desc, upper_t INTO v_desc, v_t FROM _partition_decoded WHERE pos = v_pos;
    CALL _encode_time(p_id, v_t, v_txt);
    IF v_txt IS NULL OR CAST(v_txt AS BINARY) <> CAST(v_desc AS BINARY) THEN
      CALL _fail(CONCAT('bound of partition ', v_pos, ' does not match time_encoder'));
    END IF;
  END LOOP;
END$$

DELIMITER ;
