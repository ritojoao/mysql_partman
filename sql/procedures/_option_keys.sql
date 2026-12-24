DROP PROCEDURE IF EXISTS _option_keys;

DELIMITER $$

-- Check an options object: it must be a JSON object and every key must be in p_allowed (comma list).
-- NULL options are fine. Keys match case sensitively; a key with a comma is never allowed. Raises "partman: unknown option <key>" otherwise.
CREATE PROCEDURE _option_keys(IN p_options JSON, IN p_allowed VARCHAR(400))
BEGIN
  DECLARE v_keys JSON;
  DECLARE v_key VARCHAR(64);
  DECLARE v_i, v_n INT DEFAULT 0;

  IF p_options IS NOT NULL THEN
    -- MariaDB: JSON is LONGTEXT and a parameter is not validated; JSON functions on invalid text give NULL
    IF NOT COALESCE(JSON_VALID(p_options), 0) THEN
      CALL _fail('options must be a JSON object');
    END IF;
    IF JSON_TYPE(p_options) <> 'OBJECT' THEN
      CALL _fail('options must be a JSON object');
    END IF;
    SET v_keys = JSON_KEYS(p_options), v_n = JSON_LENGTH(v_keys);
    WHILE v_i < v_n DO
      SET v_key = JSON_UNQUOTE(JSON_EXTRACT(v_keys, CONCAT('$[', v_i, ']')));
      IF LOCATE(',', v_key) > 0
         OR LOCATE(CAST(CONCAT(',', v_key, ',') AS BINARY), CAST(CONCAT(',', p_allowed, ',') AS BINARY)) = 0 THEN
        CALL _fail(CONCAT('unknown option ', LEFT(v_key, 40)));
      END IF;
      SET v_i = v_i + 1;
    END WHILE;
  END IF;
END$$

DELIMITER ;
