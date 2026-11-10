DROP FUNCTION IF EXISTS _text_format;

DELIMITER $$

-- The DATE_FORMAT / STR_TO_DATE pattern of a text time control column, by the key kept in part_config.epoch
-- (text_<format>, option text_format). Every pattern is fixed width and zero padded, so the string order of
-- the values is their time order. NULL for any other key.
--   text_datetime  2026-11-10 12:00:00 (19)    text_date      2026-11-10 (10)
--   text_compact   20261110120000 (14)         text_iso8601   2026-11-10T12:00:00 (19)
--   text_yyyymmdd  20261110 (8)
CREATE FUNCTION _text_format(p_key VARCHAR(16))
  RETURNS VARCHAR(32)
  DETERMINISTIC NO SQL
RETURN CASE p_key
  WHEN 'text_datetime' THEN '%Y-%m-%d %H:%i:%s'
  WHEN 'text_date'     THEN '%Y-%m-%d'
  WHEN 'text_compact'  THEN '%Y%m%d%H%i%s'
  WHEN 'text_iso8601'  THEN '%Y-%m-%dT%H:%i:%s'
  WHEN 'text_yyyymmdd' THEN '%Y%m%d'
  ELSE NULL
END$$

DELIMITER ;
