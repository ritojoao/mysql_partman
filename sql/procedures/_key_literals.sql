DROP PROCEDURE IF EXISTS _key_literals;

DELIMITER $$

-- A stored key (JSON array of strings, see _pk_columns) as SQL literals, `1, 'abc'`: numbers stay numbers
-- (after a check that they are numbers), everything else goes through QUOTE.
-- Raises an error when the array does not fit the key (a hand-edited partition_data_position).
CREATE PROCEDURE _key_literals(IN p_key JSON, IN p_isnum VARCHAR(64), OUT p_lit TEXT)
BEGIN
  DECLARE v_n INT DEFAULT COALESCE(JSON_LENGTH(p_key), 0);
  DECLARE v_i INT DEFAULT 0;
  DECLARE v_v TEXT;

  IF JSON_TYPE(p_key) <> 'ARRAY' OR v_n <> CHAR_LENGTH(p_isnum) - CHAR_LENGTH(REPLACE(p_isnum, ',', '')) + 1 THEN
    CALL _fail('the stored position does not fit the primary key; clear partition_data_position and restart');
  END IF;
  SET p_lit = '';
  WHILE v_i < v_n DO
    IF JSON_TYPE(JSON_EXTRACT(p_key, CONCAT('$[', v_i, ']'))) <> 'STRING' THEN
      CALL _fail('the stored position does not fit the primary key; clear partition_data_position and restart');
    END IF;
    SET v_v = JSON_UNQUOTE(JSON_EXTRACT(p_key, CONCAT('$[', v_i, ']')));
    IF SUBSTRING_INDEX(SUBSTRING_INDEX(p_isnum, ',', v_i + 1), ',', -1) = '1' AND v_v REGEXP '^-?[0-9]+([.][0-9]+)?$' THEN
      SET p_lit = CONCAT(p_lit, IF(v_i = 0, '', ', '), v_v);
    ELSE
      SET p_lit = CONCAT(p_lit, IF(v_i = 0, '', ', '), QUOTE(v_v));
    END IF;
    SET v_i = v_i + 1;
  END WHILE;
END$$

DELIMITER ;
