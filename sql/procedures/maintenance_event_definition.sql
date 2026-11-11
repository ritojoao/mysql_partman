DROP PROCEDURE IF EXISTS maintenance_event_definition;

DELIMITER $$

-- Return the CREATE EVENT statement for a maintenance event, to be run by hand: CREATE EVENT cannot be executed
-- from a stored procedure, so this one only builds the text (one row, column event_sql). One event per schema
-- gives each application schema its own schedule and DEFINER, the counterpart of pg_partman_bgw.dbname and .role.
-- The text quotes names with QUOTE(): run it in a session without NO_BACKSLASH_ESCAPES in sql_mode.
-- Options (JSON object, NULL = all defaults; a JSON null counts as not given):
--   schema   string      NULL = all managed tables, body CALL partman.run_maintenance(); a schema: body
--                        CALL partman.run_maintenance_schema('<schema>')
--   name     string      event name, at most 64 characters; default run_maintenance_event, or
--                        run_maintenance_<schema> with a schema
--   every    string      '<n> MINUTE', '<n> HOUR' or '<n> DAY', n from 1 to 999999, upper case; default '1 HOUR'
--   definer  string      'user@host' (split at the last @): DEFINER = 'user'@'host'; default none
--   enabled  boolean     false adds DISABLE; default true
-- The event is created in schema partman with IF NOT EXISTS and ON COMPLETION PRESERVE. Names are quoted as
-- identifiers (backticks doubled) and the schema, user and host as string literals (quotes and backslashes doubled).
CREATE PROCEDURE maintenance_event_definition(IN p_options JSON)
BEGIN
  DECLARE v_val JSON;
  DECLARE v_txt TEXT;
  DECLARE v_schema, v_name, v_every TEXT DEFAULT NULL;
  DECLARE v_user, v_host TEXT;
  DECLARE v_enabled TINYINT;
  DECLARE v_n VARCHAR(16);
  DECLARE v_unit VARCHAR(16);
  DECLARE v_bs VARCHAR(2) DEFAULT CHAR(92 USING utf8mb4);
  DECLARE v_nl VARCHAR(2) DEFAULT CHAR(10 USING utf8mb4);
  DECLARE v_body, v_sql, v_def LONGTEXT;

  CALL _option_keys(p_options, 'schema,name,every,definer,enabled');

  SET v_val = IF(p_options IS NULL, NULL, JSON_EXTRACT(p_options, '$.schema'));
  IF v_val IS NOT NULL AND JSON_TYPE(v_val) <> 'NULL' THEN
    IF JSON_TYPE(v_val) <> 'STRING' OR JSON_UNQUOTE(v_val) = '' OR CHAR_LENGTH(JSON_UNQUOTE(v_val)) > 64 THEN
      CALL _fail('option schema must be a string of 1 to 64 characters');
    END IF;
    SET v_schema = JSON_UNQUOTE(v_val);
  END IF;

  SET v_val = IF(p_options IS NULL, NULL, JSON_EXTRACT(p_options, '$.name'));
  IF v_val IS NOT NULL AND JSON_TYPE(v_val) <> 'NULL' THEN
    IF JSON_TYPE(v_val) <> 'STRING' OR JSON_UNQUOTE(v_val) = '' THEN
      CALL _fail('option name must be a non-empty string');
    END IF;
    IF CHAR_LENGTH(JSON_UNQUOTE(v_val)) > 64 THEN
      CALL _fail('option name is longer than 64 characters');
    END IF;
    SET v_name = JSON_UNQUOTE(v_val);
  END IF;
  IF v_name IS NULL THEN
    SET v_name = IF(v_schema IS NULL, 'run_maintenance_event', CONCAT('run_maintenance_', v_schema));
    IF CHAR_LENGTH(v_name) > 64 THEN
      CALL _fail('default event name is longer than 64 characters, set option name');
    END IF;
  END IF;

  SET v_every = '1 HOUR';
  SET v_val = IF(p_options IS NULL, NULL, JSON_EXTRACT(p_options, '$.every'));
  IF v_val IS NOT NULL AND JSON_TYPE(v_val) <> 'NULL' THEN
    -- ^[1-9][0-9]{0,5} (MINUTE|HOUR|DAY)$ without REGEXP: its end anchor accepts a trailing newline and its case
    -- rules differ between MySQL and MariaDB
    SET v_txt = IF(JSON_TYPE(v_val) = 'STRING', JSON_UNQUOTE(v_val), NULL);
    IF v_txt IS NULL OR CHAR_LENGTH(v_txt) - CHAR_LENGTH(REPLACE(v_txt, ' ', '')) <> 1 THEN
      CALL _fail('option every must be like 30 MINUTE, 1 HOUR or 2 DAY (1 to 999999)');
    END IF;
    SET v_n = LEFT(SUBSTRING_INDEX(v_txt, ' ', 1), 16), v_unit = LEFT(SUBSTRING_INDEX(v_txt, ' ', -1), 16);
    IF CHAR_LENGTH(SUBSTRING_INDEX(v_txt, ' ', 1)) > 6 OR CHAR_LENGTH(v_unit) > 6
       OR v_n <> CAST(CAST(v_n AS UNSIGNED) AS CHAR) OR CAST(v_n AS UNSIGNED) < 1
       OR CAST(v_unit AS BINARY) NOT IN ('MINUTE', 'HOUR', 'DAY') THEN
      CALL _fail('option every must be like 30 MINUTE, 1 HOUR or 2 DAY (1 to 999999)');
    END IF;
    SET v_every = v_txt;
  END IF;

  SET v_val = IF(p_options IS NULL, NULL, JSON_EXTRACT(p_options, '$.definer'));
  IF v_val IS NOT NULL AND JSON_TYPE(v_val) <> 'NULL' THEN
    SET v_txt = IF(JSON_TYPE(v_val) = 'STRING', JSON_UNQUOTE(v_val), NULL);
    IF v_txt IS NULL OR LOCATE('@', v_txt) = 0 THEN
      CALL _fail('option definer must be user@host');
    END IF;
    SET v_host = SUBSTRING_INDEX(v_txt, '@', -1), v_user = LEFT(v_txt, CHAR_LENGTH(v_txt) - CHAR_LENGTH(v_host) - 1);
    IF v_user = '' OR v_host = '' THEN
      CALL _fail('option definer must be user@host');
    END IF;
    SET v_def = CONCAT('DEFINER = ',
                       '''', REPLACE(REPLACE(v_user, v_bs, CONCAT(v_bs, v_bs)), '''', ''''''), '''@',
                       '''', REPLACE(REPLACE(v_host, v_bs, CONCAT(v_bs, v_bs)), '''', ''''''), ''' ');
  ELSE
    SET v_def = '';
  END IF;

  CALL _option_bool(p_options, 'enabled', 1, FALSE, v_enabled);

  IF v_schema IS NULL THEN
    SET v_body = 'CALL partman.run_maintenance()';
  ELSE
    SET v_body = CONCAT('CALL partman.run_maintenance_schema(''',
                        REPLACE(REPLACE(v_schema, v_bs, CONCAT(v_bs, v_bs)), '''', ''''''), ''')');
  END IF;

  SET v_sql = CONCAT('CREATE ', v_def, 'EVENT IF NOT EXISTS `partman`.', _qi(v_name), v_nl,
                     '  ON SCHEDULE EVERY ', v_every, v_nl,
                     '  ON COMPLETION PRESERVE', v_nl,
                     IF(v_enabled = 1, '', CONCAT('  DISABLE', v_nl)),
                     '  COMMENT ''mysql_partman: ',
                     IF(v_schema IS NULL, 'CALL partman.run_maintenance()', 'CALL partman.run_maintenance_schema()'), '''', v_nl,
                     '  DO ', v_body, ';');

  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    event_sql LONGTEXT NOT NULL
  );
  INSERT INTO partman_result VALUES (v_sql);
  CALL _emit_result(NULL);
END$$

DELIMITER ;
