DROP PROCEDURE IF EXISTS drop_partition;

DELIMITER $$

-- Apply retention once to a time or an id table (read from part_config), now, without changing part_config.
-- Same as drop_partition_time and drop_partition_id, with options in a JSON object instead of positional
-- arguments. Every key is optional; NULL or absent means the configured value:
--   retention            string, as part_config.retention
--   keep_table           true = exchange the partitions into archive tables, false = drop them
--   retention_schema     schema for the archive tables (default: retention_schema, else the table's schema)
--   keep_index           true = archive tables keep their secondary indexes, false = they lose them
--                        (default: the retention_keep_index column)
--   reference_timestamp  time tables only: 'YYYY-MM-DD HH:MM:SS[.ffffff]', the time to decide "old" against
--                        instead of the current time. A wall-clock value in the time zone of the table (UTC for
--                        integer epoch and UUID tables), read the way the current time is. Fractions are dropped.
--   dry_run              true = return the statements (action, statement, message) without running them
-- The last partition before pmax (the last one when there is no pmax) is never removed. Logged as retention.
CREATE PROCEDURE drop_partition(IN p_table VARCHAR(261), IN p_options JSON)
BEGIN
  DECLARE v_id INT UNSIGNED;
  DECLARE v_ptype VARCHAR(8);
  DECLARE v_val JSON;
  DECLARE v_txt TEXT;
  DECLARE v_retention VARCHAR(32);
  DECLARE v_rschema VARCHAR(64);
  DECLARE v_keep, v_keepidx, v_dry TINYINT;
  DECLARE v_ref DATETIME;

  CALL _option_keys(p_options, 'retention,keep_table,retention_schema,keep_index,reference_timestamp,dry_run');
  IF p_options IS NOT NULL THEN
    IF JSON_CONTAINS_PATH(p_options, 'one', '$.retention') THEN
      SET v_val = JSON_EXTRACT(p_options, '$.retention');
      IF JSON_TYPE(v_val) = 'STRING' AND CHAR_LENGTH(JSON_UNQUOTE(v_val)) <= 32 THEN
        SET v_retention = JSON_UNQUOTE(v_val);
      ELSEIF JSON_TYPE(v_val) <> 'NULL' THEN
        CALL _fail('option retention must be a string of at most 32 characters');
      END IF;
    END IF;
    IF JSON_CONTAINS_PATH(p_options, 'one', '$.retention_schema') THEN
      SET v_val = JSON_EXTRACT(p_options, '$.retention_schema');
      IF JSON_TYPE(v_val) = 'STRING' AND CHAR_LENGTH(JSON_UNQUOTE(v_val)) <= 64 THEN
        SET v_rschema = JSON_UNQUOTE(v_val);
      ELSEIF JSON_TYPE(v_val) <> 'NULL' THEN
        CALL _fail('option retention_schema must be a string of at most 64 characters');
      END IF;
    END IF;
    IF JSON_CONTAINS_PATH(p_options, 'one', '$.keep_table') AND JSON_TYPE(JSON_EXTRACT(p_options, '$.keep_table')) <> 'NULL' THEN
      CALL _option_bool(p_options, 'keep_table', 0, FALSE, v_keep);
    END IF;
    IF JSON_CONTAINS_PATH(p_options, 'one', '$.keep_index') AND JSON_TYPE(JSON_EXTRACT(p_options, '$.keep_index')) <> 'NULL' THEN
      CALL _option_bool(p_options, 'keep_index', 0, FALSE, v_keepidx);
    END IF;
    IF JSON_CONTAINS_PATH(p_options, 'one', '$.dry_run') AND JSON_TYPE(JSON_EXTRACT(p_options, '$.dry_run')) <> 'NULL' THEN
      CALL _option_bool(p_options, 'dry_run', 0, FALSE, v_dry);
    END IF;
    IF JSON_CONTAINS_PATH(p_options, 'one', '$.reference_timestamp') THEN
      SET v_val = JSON_EXTRACT(p_options, '$.reference_timestamp');
      IF JSON_TYPE(v_val) = 'STRING' THEN
        SET v_txt = JSON_UNQUOTE(v_val);
        -- Checked as text first: under strict mode a CAST of a date that does not exist is an error, not NULL.
        IF v_txt REGEXP '^[1-9][0-9]{3}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01]) ([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]([.][0-9]{1,6})?$' THEN
          IF CAST(SUBSTRING(v_txt, 9, 2) AS UNSIGNED) <= DAY(LAST_DAY(CONCAT(LEFT(v_txt, 7), '-01'))) THEN
            SET v_ref = CAST(LEFT(v_txt, 19) AS DATETIME);
          END IF;
        END IF;
        IF v_ref IS NULL OR v_ref < '1000-01-01 00:00:00' OR DATE_FORMAT(v_ref, '%Y-%m-%d %H:%i:%s') <> LEFT(v_txt, 19) THEN
          CALL _fail('option reference_timestamp must be a valid datetime, ''YYYY-MM-DD HH:MM:SS''');
        END IF;
      ELSEIF JSON_TYPE(v_val) <> 'NULL' THEN
        CALL _fail('option reference_timestamp must be a valid datetime, ''YYYY-MM-DD HH:MM:SS''');
      END IF;
    END IF;
  END IF;

  SET v_id = _config_id(p_table);
  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  SET v_ptype = (SELECT partition_type FROM part_config WHERE id = v_id);
  IF v_ref IS NOT NULL AND v_ptype <> 'time' THEN
    CALL _fail('option reference_timestamp is only for time tables');
  END IF;
  CALL _drop_partition(p_table, v_ptype, v_retention, v_keep, v_rschema, COALESCE(v_dry, FALSE), v_keepidx, v_ref);
END$$

DELIMITER ;
