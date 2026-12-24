DROP PROCEDURE IF EXISTS _split_name;

DELIMITER $$

-- Splits a qualified table name into schema and table. The one parser used by every entry point.
-- Each part is quoted (`...`, a backtick inside is doubled, any other character is literal) or unquoted
-- (no dot, no backtick; the schema ends at the first dot, the table runs to the end). Parts may be mixed.
-- A valid name in the schema mysql, sys, partman, information_schema or performance_schema raises an error: the
-- routines run as their definer, so no caller may point them at those tables.
-- No other error: when the text is not a valid name (NULL, empty, one part, an empty part, three parts,
-- text after a closing backtick, an unterminated quote, a part over 64 characters) both OUT values are NULL
-- and the caller decides what to say. No trimming: spaces are part of an unquoted name.
CREATE PROCEDURE _split_name(IN p_name VARCHAR(261), OUT p_schema VARCHAR(64), OUT p_table VARCHAR(64))
main: BEGIN
  DECLARE v_len INT DEFAULT CHAR_LENGTH(p_name);
  DECLARE v_pos INT DEFAULT 1;
  DECLARE v_part INT DEFAULT 1;
  DECLARE v_end INT;
  DECLARE v_raw VARCHAR(261);
  DECLARE v_name VARCHAR(261);
  DECLARE v_s VARCHAR(261);
  DECLARE v_t VARCHAR(261);

  SET p_schema = NULL, p_table = NULL;
  IF p_name IS NULL OR v_len = 0 THEN
    LEAVE main;
  END IF;
  WHILE v_part <= 2 DO
    IF v_pos > v_len THEN
      LEAVE main;                                   -- a part is missing
    END IF;
    IF SUBSTRING(p_name, v_pos, 1) = '`' THEN
      -- quoted: the closing backtick is the first one not followed by another backtick
      SET v_end = v_pos + 1;
      scan: LOOP
        SET v_end = LOCATE('`', p_name, v_end);
        IF v_end = 0 THEN
          LEAVE main;                               -- unterminated
        END IF;
        IF SUBSTRING(p_name, v_end + 1, 1) = '`' THEN
          SET v_end = v_end + 2;                    -- doubled backtick: skip both
        ELSE
          LEAVE scan;
        END IF;
      END LOOP;
      SET v_name = REPLACE(SUBSTRING(p_name, v_pos + 1, v_end - v_pos - 1), '``', '`'),
          v_pos = v_end + 1;
    ELSE
      -- unquoted: up to the next dot (schema) or to the end (table)
      IF v_part = 1 THEN
        SET v_end = LOCATE('.', p_name, v_pos);
        IF v_end = 0 THEN
          LEAVE main;
        END IF;
        SET v_raw = SUBSTRING(p_name, v_pos, v_end - v_pos);
      ELSE
        SET v_end = v_len + 1, v_raw = SUBSTRING(p_name, v_pos);
      END IF;
      IF LOCATE('`', v_raw) > 0 OR LOCATE('.', v_raw) > 0 THEN
        LEAVE main;
      END IF;
      SET v_name = v_raw, v_pos = v_end;
    END IF;
    IF CHAR_LENGTH(v_name) NOT BETWEEN 1 AND 64 THEN
      LEAVE main;
    END IF;
    IF v_part = 1 THEN
      IF SUBSTRING(p_name, v_pos, 1) <> '.' THEN
        LEAVE main;                                 -- junk after the schema
      END IF;
      SET v_s = v_name, v_pos = v_pos + 1;
    ELSE
      IF v_pos <= v_len THEN
        LEAVE main;                                 -- junk after the table
      END IF;
      SET v_t = v_name;
    END IF;
    SET v_part = v_part + 1;
  END WHILE;
  IF LOWER(v_s) IN ('mysql', 'sys', 'partman', 'information_schema', 'performance_schema') THEN
    CALL _fail(CONCAT('schema ', v_s, ' is reserved: partman does not work on its tables'));
  END IF;
  SET p_schema = v_s, p_table = v_t;
END$$

DELIMITER ;
