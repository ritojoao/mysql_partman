DROP PROCEDURE IF EXISTS restore_partition;

DELIMITER $$

-- Bring a cold partition back (cold -> warm): load the verified export of one partition into an archive table named
-- <table>_<partition> (as retention names it), in retention_schema or the schema of the managed table. The table is
-- created like the managed table without partitioning. The files are the ones export_partition wrote: Aurora MySQL
-- LOAD DATA FROM S3, MySQL and MariaDB LOAD DATA INFILE (inside secure_file_priv, FILE privilege). A parquet export
-- cannot be restored by the server. The manifest row (part_export, status verified) gives format, file and row count.
-- Options (JSON, all optional):
--   target       where the files are; default the target_uri of the manifest row
--   restore_schema  schema of the new table; default part_config.retention_schema, else the schema of the managed table
--   replace      true = replace an existing archive table (kept until the load is verified); default false: refused
--   allow_live   true = restore although the partition still exists in the managed table; default false: refused
--   dry_run      true = return the LOAD statement, create nothing
--   verify       true = second step after a pending load (see below): count the table and finish; with replace, the
--                replaced table is dropped on success and put back on a mismatch
-- The new table is counted: COUNT(*) must equal rows_exported of the manifest, else the table is dropped and the call
-- fails with 'restore row count differs'. A server error (missing file, privilege) fails with 'restore failed errno
-- N: ...', also without leaving a table. part_log action restore; part_export is not changed.
-- MySQL does not allow LOAD DATA inside a routine (errno 1295; Aurora may behave the same): the call then leaves the empty
-- table, returns the statement with the message 'pending: ...' (part_log status skip) and the client runs the statement
-- and calls restore_partition again with {"verify": true}. MariaDB loads inside the call.
-- Result set and partman.partman_result, one row: action, statement, message ('restored: N rows', NULL for a dry run).
CREATE PROCEDURE restore_partition(IN p_table VARCHAR(261), IN p_partition VARCHAR(64), IN p_options JSON)
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_target VARCHAR(512) DEFAULT '';
  DECLARE v_rschema VARCHAR(64) DEFAULT '';
  DECLARE v_dry, v_replace, v_live, v_verify TINYINT;
  DECLARE v_pending BOOL;
  DECLARE v_stmt LONGTEXT;
  DECLARE v_rows BIGINT;
  DECLARE v_lwt INT UNSIGNED;
  DECLARE v_base BIGINT;
  DECLARE v_locked BOOL DEFAULT FALSE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF v_locked THEN
      DO RELEASE_LOCK('partman.maintenance');
    END IF;
    RESIGNAL;
  END;

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  IF p_partition IS NULL OR p_partition = '' THEN
    CALL _fail('partition name is required');
  END IF;
  CALL _option_keys(p_options, 'target,restore_schema,replace,allow_live,dry_run,verify');
  CALL _option_bool(p_options, 'dry_run', 0, FALSE, v_dry);
  CALL _option_bool(p_options, 'replace', 0, FALSE, v_replace);
  CALL _option_bool(p_options, 'allow_live', 0, FALSE, v_live);
  CALL _option_bool(p_options, 'verify', 0, FALSE, v_verify);
  IF v_verify AND v_dry THEN
    CALL _fail('options verify and dry_run cannot be combined');
  END IF;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.target') THEN
    IF JSON_TYPE(JSON_EXTRACT(p_options, '$.target')) <> 'STRING' THEN
      CALL _fail('option target must be a string');
    END IF;
    SET v_target = JSON_UNQUOTE(JSON_EXTRACT(p_options, '$.target'));
    IF CHAR_LENGTH(v_target) > 512 THEN
      CALL _fail('target is longer than 512 characters');
    END IF;
    IF NOT (v_target REGEXP '^s3-[A-Za-z0-9-]+://.' OR v_target REGEXP '^file:///.') THEN
      CALL _fail('target must be s3-<region>://bucket/prefix or file:///dir/prefix');
    END IF;
  END IF;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.restore_schema') THEN
    IF JSON_TYPE(JSON_EXTRACT(p_options, '$.restore_schema')) <> 'STRING' THEN
      CALL _fail('option restore_schema must be a string');
    END IF;
    SET v_rschema = JSON_UNQUOTE(JSON_EXTRACT(p_options, '$.restore_schema'));
    IF CHAR_LENGTH(v_rschema) > 64 THEN
      CALL _fail('restore_schema is longer than 64 characters');
    END IF;
  END IF;
  SET v_lwt = LEAST(GREATEST((SELECT lock_wait_timeout FROM part_config WHERE id = v_id), 1), 3600);

  SET @partman_run_id = NULL;
  SET v_base = COALESCE((SELECT MAX(id) FROM part_log), 0);
  IF NOT v_dry THEN
    IF COALESCE(GET_LOCK('partman.maintenance', v_lwt), 0) <> 1 THEN
      CALL _fail('a maintenance run or another manual operation holds the lock partman.maintenance; try again later');
    END IF;
    SET v_locked = TRUE;
  END IF;
  CALL _restore_one(v_id, p_partition, v_target, v_rschema, v_dry, v_replace, v_live, v_verify, v_stmt, v_rows, v_pending);
  IF v_locked THEN
    DO RELEASE_LOCK('partman.maintenance');
    SET v_locked = FALSE;
  END IF;

  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    action    VARCHAR(32) NOT NULL,
    statement LONGTEXT NULL,
    message   TEXT NULL
  );
  INSERT INTO partman_result
  SELECT action, statement,
         CASE status WHEN 'ok' THEN CONCAT('restored: ', v_rows, ' rows')
                     WHEN 'skip' THEN 'pending: run the statement with the client, then call restore_partition with {"verify": true}'
                     ELSE message END
    FROM part_log
   WHERE id > v_base AND config_id = v_id AND action = 'restore' AND status IN ('ok', 'dry_run', 'skip') ORDER BY id;
  CALL _emit_result(NULL);
END$$

DELIMITER ;
