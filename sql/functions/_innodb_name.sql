DROP FUNCTION IF EXISTS _innodb_name;

DELIMITER $$

-- A schema or table name as InnoDB writes it in information_schema.INNODB_TABLES.NAME and
-- INNODB_TABLESPACES.NAME (the "filename" encoding): A-Z, a-z, 0-9 and _ stay, every other character becomes
-- @ plus 4 lowercase hex digits of its UCS-2 code point (space = @0020, dash = @002d). The full name of a table
-- is _innodb_name(schema) '/' _innodb_name(table); a partition adds '#p#' and a subpartition '#sp#'.
-- Limits, both return NULL (the caller then skips its check): characters outside the BMP, and the letters that
-- the server encodes with a two-character code (U+00C0-U+05FF, U+1E00-U+1FFF, U+2160-U+217F, U+24B0-U+24EF,
-- U+FF20-U+FF5F: accented Latin, Greek, Cyrillic, fullwidth); that table is not reproduced here.
-- The case of the letters is kept: compare with LOWER on both sides when lower_case_table_names is not 0.
CREATE FUNCTION _innodb_name(p_name VARCHAR(64)) RETURNS VARCHAR(400)
  DETERMINISTIC NO SQL
BEGIN
  DECLARE v_i, v_n, v_cp INT;
  DECLARE v_h VARCHAR(8);
  DECLARE v_out VARCHAR(400) DEFAULT '';
  SET v_i = 1, v_n = CHAR_LENGTH(p_name);
  WHILE v_i <= v_n DO
    SET v_h = HEX(CONVERT(SUBSTRING(p_name, v_i, 1) USING utf16));
    IF CHAR_LENGTH(v_h) <> 4 THEN
      RETURN NULL;
    END IF;
    SET v_cp = CONV(v_h, 16, 10);
    IF v_cp BETWEEN 48 AND 57 OR v_cp BETWEEN 65 AND 90 OR v_cp BETWEEN 97 AND 122 OR v_cp = 95 THEN
      SET v_out = CONCAT(v_out, CHAR(v_cp USING ascii));
    ELSEIF v_cp BETWEEN 192 AND 1535 OR v_cp BETWEEN 7680 AND 8191 OR v_cp BETWEEN 8544 AND 8575
        OR v_cp BETWEEN 9392 AND 9455 OR v_cp BETWEEN 65312 AND 65375 THEN
      RETURN NULL;
    ELSE
      SET v_out = CONCAT(v_out, '@', LOWER(v_h));
    END IF;
    SET v_i = v_i + 1;
  END WHILE;
  RETURN v_out;
END$$

DELIMITER ;
