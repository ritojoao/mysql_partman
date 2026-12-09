DROP PROCEDURE IF EXISTS _export_opts;

DELIMITER $$

-- Read and check the options target and format of export_partition (p_server = 1) and record_export (p_server = 0).
-- Missing: part_config.export_target and export_format. p_server = 1 accepts format csv or text and a target that
-- starts with s3-<region>:// or file:///; p_server = 0 accepts any target and a format of 1 to 8 lower case letters or digits.
CREATE PROCEDURE _export_opts(IN p_id INT UNSIGNED, IN p_options JSON, IN p_server BOOL,
                              OUT p_target VARCHAR(512), OUT p_format VARCHAR(8))
BEGIN
  DECLARE v_target, v_format TEXT;
  SELECT export_target, export_format INTO v_target, v_format FROM part_config WHERE id = p_id;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.target') THEN
    IF JSON_TYPE(JSON_EXTRACT(p_options, '$.target')) <> 'STRING' THEN
      CALL _fail('option target must be a string');
    END IF;
    SET v_target = JSON_UNQUOTE(JSON_EXTRACT(p_options, '$.target'));
  END IF;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.format') THEN
    IF JSON_TYPE(JSON_EXTRACT(p_options, '$.format')) <> 'STRING' THEN
      CALL _fail('option format must be a string');
    END IF;
    SET v_format = LOWER(JSON_UNQUOTE(JSON_EXTRACT(p_options, '$.format')));
  END IF;
  IF v_target IS NULL OR v_target = '' THEN
    CALL _fail('no target: pass the option target or set part_config.export_target');
  END IF;
  IF CHAR_LENGTH(v_target) > 512 THEN
    CALL _fail('target is longer than 512 characters');
  END IF;
  SET p_target = v_target;
  -- a format longer than 8 characters can never be valid; the message depends on the mode
  IF v_format IS NOT NULL AND CHAR_LENGTH(v_format) > 8 THEN
    CALL _fail(IF(p_server, 'format must be csv or text', 'format must be 1 to 8 lower case letters or digits'));
  END IF;
  SET p_format = v_format;
  IF p_server THEN
    IF p_format NOT IN ('csv', 'text') THEN
      CALL _fail('format must be csv or text');
    END IF;
    IF NOT (p_target REGEXP '^s3-[A-Za-z0-9-]+://.' OR p_target REGEXP '^file:///.') THEN
      CALL _fail('target must be s3-<region>://bucket/prefix or file:///dir/prefix');
    END IF;
  ELSEIF p_format IS NULL OR NOT (p_format REGEXP '^[a-z0-9]{1,8}$') THEN
    CALL _fail('format must be 1 to 8 lower case letters or digits');
  END IF;
END$$

DELIMITER ;
