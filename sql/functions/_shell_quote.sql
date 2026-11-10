DROP FUNCTION IF EXISTS _shell_quote;

DELIMITER $$

-- Quotes one word for a POSIX shell; the result is safe inside a command line pasted into sh or bash.
-- Wraps the text in single quotes and writes each single quote as '\'' (CHAR(39) CHAR(92) CHAR(39) CHAR(39)).
-- NULL gives NULL.
CREATE FUNCTION _shell_quote(p_text TEXT) RETURNS TEXT
  DETERMINISTIC NO SQL
RETURN CONCAT(CHAR(39), REPLACE(p_text, CHAR(39), CONCAT(CHAR(39), CHAR(92), CHAR(39), CHAR(39))), CHAR(39))$$

DELIMITER ;
