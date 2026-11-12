DROP FUNCTION IF EXISTS _bin_bound_hex;

DELIMITER $$

-- A BINARY(16) RANGE COLUMNS bound as information_schema.PARTITIONS.PARTITION_DESCRIPTION shows it, to its 32
-- uppercase hex digits; NULL for NULL and for anything that is not 16 bytes. Servers render the bound in one of two ways:
--   hex       '_binary 0x019b...' or 'X''019B...''' (MySQL always; MariaDB when the bytes are not valid utf8)
--   string    '''\Z\0\0...''' (MariaDB when the 16 bytes are valid utf8): the bytes as text between quotes, with
--             0x00, 0x0A, 0x0D and 0x5C written as \0, \n, \r and \\, and the quote doubled; other bytes as they are
-- The string form is decoded back to the bytes (\t, \b and \Z are read too).
CREATE FUNCTION _bin_bound_hex(p_desc VARCHAR(255) CHARACTER SET utf8mb4)
  RETURNS CHAR(32)
  DETERMINISTIC NO SQL
BEGIN
  DECLARE v_s VARCHAR(255) CHARACTER SET utf8mb4;
  DECLARE v_bin VARBINARY(255) DEFAULT '';
  DECLARE v_c VARCHAR(1) CHARACTER SET utf8mb4;
  DECLARE v_i INT DEFAULT 2;
  DECLARE v_n INT;
  IF p_desc IS NULL THEN
    RETURN NULL;
  END IF;
  IF p_desc REGEXP '^(_binary )?(0[xX]|[xX]'')[0-9A-Fa-f]{32}''?$' THEN
    RETURN UPPER(SUBSTRING(REGEXP_REPLACE(p_desc, '^(_binary )?(0[xX]|[xX]'')', ''), 1, 32));
  END IF;
  SET v_s = IF(LEFT(p_desc, 8) = '_binary ', SUBSTRING(p_desc, 9), p_desc);
  SET v_n = CHAR_LENGTH(v_s);
  IF v_n < 2 OR LEFT(v_s, 1) <> '''' OR RIGHT(v_s, 1) <> '''' THEN
    RETURN NULL;
  END IF;
  WHILE v_i < v_n DO
    SET v_c = SUBSTRING(v_s, v_i, 1);
    IF BINARY v_c = CHAR(92) AND v_i + 1 < v_n THEN
      SET v_i = v_i + 1, v_c = SUBSTRING(v_s, v_i, 1);
      SET v_bin = CONCAT(v_bin, CASE BINARY v_c
                                  WHEN '0' THEN UNHEX('00') WHEN 'n' THEN UNHEX('0A') WHEN 'r' THEN UNHEX('0D')
                                  WHEN 't' THEN UNHEX('09') WHEN 'b' THEN UNHEX('08') WHEN 'Z' THEN UNHEX('1A')
                                  ELSE CAST(v_c AS BINARY) END);
    ELSEIF v_c = '''' AND v_i + 1 < v_n AND SUBSTRING(v_s, v_i + 1, 1) = '''' THEN
      SET v_i = v_i + 1, v_bin = CONCAT(v_bin, UNHEX('27'));
    ELSE
      SET v_bin = CONCAT(v_bin, CAST(v_c AS BINARY));
    END IF;
    SET v_i = v_i + 1;
  END WHILE;
  RETURN IF(LENGTH(v_bin) = 16, HEX(v_bin), NULL);
END$$

DELIMITER ;
