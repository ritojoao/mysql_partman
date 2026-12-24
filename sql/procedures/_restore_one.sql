DROP PROCEDURE IF EXISTS _restore_one;

DELIMITER $$

-- Bring one exported partition back into an archive table (cold -> warm). Behind restore_partition. The caller holds
-- partman.maintenance when it needs it. Writes part_log (action 'restore'); changes nothing in part_export.
--   p_target    '' = the target_uri of the manifest row; else s3-<region>://bucket/prefix or file:///dir/prefix (same
--               layout export_partition writes), already checked
--   p_schema    '' = part_config.retention_schema, else the schema of the managed table
--   p_dry_run   log and return the LOAD statement, create nothing
--   p_replace   1 = an existing archive table is replaced (kept until the load is verified); 0 = it is an error
--   p_allow_live 1 = restore even when the partition still exists in the managed table
--   p_verify    1 = second step after a pending load: count the table loaded by the client and finish (see below)
--   p_pending   OUT 1 = the server refused LOAD DATA inside a routine (errno 1295, MySQL and possibly Aurora): the empty
--               table is kept and the statement is returned for the client to run, then restore_partition is called
--               again with verify
-- The archive table is created like the managed table without partitioning, loaded, and counted: only when COUNT(*)
-- equals rows_exported of the manifest does the restore stand. Any other outcome drops the new table (and puts a
-- replaced table back) and raises an error.
-- The replaced table is kept as <name>_mpmold (a shortened name with a hash when that is over 64 characters). While it
-- exists, only verify is accepted: it may be the only copy of the original. A table with INVISIBLE columns is not
-- replaced, the export does not hold their values, nor is one marked '[partman:unexported]' (see _retention_apply).
-- The new table gets '[partman:restored]' in its comment, so that the warm drop of the cold tier leaves it alone, and
-- '[partman:pending]' until its rows are counted, so that retention does not exchange a partition into a table that a
-- client is about to load. verify takes only a table with '[partman:pending]', so that a table of another origin is
-- never dropped for a count that differs.
CREATE PROCEDURE _restore_one(IN p_id INT UNSIGNED, IN p_partition VARCHAR(64), IN p_target VARCHAR(512),
                              IN p_schema VARCHAR(64), IN p_dry_run BOOL, IN p_replace BOOL, IN p_allow_live BOOL,
                              IN p_verify BOOL, OUT p_statement LONGTEXT, OUT p_rows BIGINT, OUT p_pending BOOL)
BEGIN
  DECLARE v_schema, v_table, v_rschema, v_aschema, v_archive, v_old, v_safe VARCHAR(64);
  DECLARE v_format VARCHAR(8);
  DECLARE v_uri VARCHAR(1024);
  DECLARE v_afq, v_fq VARCHAR(300);
  DECLARE v_stmt TEXT;
  DECLARE v_fields VARCHAR(100);
  DECLARE v_expected, v_count BIGINT;
  DECLARE v_exists, v_hasold, v_created BOOL DEFAULT FALSE;
  DECLARE v_errno, v_step INT DEFAULT 0;
  DECLARE v_emsg TEXT;
  DECLARE v_lwt INT UNSIGNED;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET SESSION lock_wait_timeout = v_old_lwt;
    RESIGNAL;
  END;

  SELECT table_schema, table_name, retention_schema, lock_wait_timeout
    INTO v_schema, v_table, v_rschema, v_lwt FROM part_config WHERE id = p_id;
  IF NOT EXISTS (SELECT 1 FROM information_schema.TABLES
                  WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND TABLE_TYPE = 'BASE TABLE') THEN
    CALL _fail(CONCAT('managed table does not exist: ', LEFT(v_schema, 30), '.', LEFT(v_table, 40)));
  END IF;

  -- the manifest: the latest verified export the server can read
  SELECT format, target_uri, rows_exported INTO v_format, v_uri, v_expected
    FROM part_export
   WHERE parent_schema = v_schema AND parent_table = v_table AND partition_name = p_partition
     AND status = 'verified' AND format IN ('csv', 'text')
   ORDER BY finished_at DESC, id DESC LIMIT 1;
  IF v_format IS NULL THEN
    SET v_format = (SELECT format FROM part_export
                     WHERE parent_schema = v_schema AND parent_table = v_table AND partition_name = p_partition
                       AND status = 'verified' ORDER BY finished_at DESC, id DESC LIMIT 1);
    IF v_format = 'parquet' THEN
      CALL _fail('parquet cannot be restored by the server, read it with DuckDB');
    ELSEIF v_format IS NOT NULL THEN
      CALL _fail(CONCAT('format ', v_format, ' cannot be restored by the server, use an external tool'));
    END IF;
    CALL _fail(CONCAT('no verified export of ', p_partition, ' in part_export'));
  END IF;
  IF v_expected IS NULL THEN
    CALL _fail(CONCAT('manifest of ', p_partition, ' has no row count'));
  END IF;

  IF p_target <> '' THEN
    SET v_fields = IF(v_format = 'csv', '.csv', '.txt');
    IF RIGHT(v_uri, CHAR_LENGTH(v_fields) + 8) = CONCAT('.archive', v_fields) THEN
      SET v_fields = CONCAT('.archive', v_fields);
    END IF;
    SET v_safe = REPLACE(REPLACE(p_partition, '/', '_'), '\\', '_');
    IF LEFT(p_target, 3) = 's3-' THEN
      SET v_uri = CONCAT(p_target, '_', v_safe);
    ELSE
      SET v_uri = CONCAT(SUBSTRING(p_target, 8), '_', v_safe, v_fields);
    END IF;
  END IF;

  IF NOT p_allow_live AND NOT p_verify AND EXISTS (SELECT 1 FROM information_schema.PARTITIONS
                                   WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table
                                     AND PARTITION_NAME = p_partition) THEN
    CALL _fail(CONCAT('partition ', p_partition, ' still exists in ', LEFT(v_table, 40), ': pass allow_live'));
  END IF;

  SET v_aschema = COALESCE(NULLIF(p_schema, ''), NULLIF(v_rschema, ''), v_schema),
      v_archive = _archive_name(v_schema, v_table, p_partition),
      v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table)),
      v_afq = CONCAT(_qi(v_aschema), '.', _qi(v_archive));
  IF NOT EXISTS (SELECT 1 FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = v_aschema) THEN
    CALL _fail(CONCAT('schema ', v_aschema, ' does not exist'));
  END IF;
  SET v_exists = EXISTS (SELECT 1 FROM information_schema.TABLES
                          WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive);
  IF p_verify THEN
    IF NOT v_exists THEN
      CALL _fail(CONCAT('table ', v_aschema, '.', v_archive, ' does not exist: nothing to verify'));
    END IF;
    -- a count that differs drops the table: only one this procedure created for a load may get there
    IF NOT EXISTS (SELECT 1 FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive
                      AND TABLE_COMMENT LIKE '%[partman:pending]%') THEN
      CALL _fail(CONCAT('table ', v_archive, ' does not wait for a restore: nothing to verify'));
    END IF;
  ELSEIF v_exists AND NOT p_replace THEN
    CALL _fail(CONCAT('table ', v_aschema, '.', v_archive, ' already exists: pass replace'));
  END IF;

  SET v_old = IF(CHAR_LENGTH(v_archive) <= 57, CONCAT(v_archive, '_mpmold'),
                 CONCAT(LEFT(v_archive, 48), '_', LEFT(SHA2(v_archive, 256), 8), '_mpmold'));
  -- see _retention_apply: the rows of a marked table are in no export
  IF v_exists AND NOT p_verify AND EXISTS (SELECT 1 FROM information_schema.TABLES
                                            WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive
                                              AND TABLE_COMMENT LIKE '%[partman:unexported]%') THEN
    CALL _fail('cannot replace a table marked [partman:unexported]: no export holds its rows, rename it first');
  END IF;
  IF NOT p_verify AND NOT p_dry_run THEN
    IF v_old = v_archive OR EXISTS (SELECT 1 FROM information_schema.TABLES
                                     WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_old) THEN
      CALL _fail(CONCAT('table ', LEFT(v_old, 64), ' exists (restore pending?): run verify, or rename it'));
    END IF;
    IF v_exists AND EXISTS (SELECT 1 FROM information_schema.COLUMNS
                             WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive
                               AND EXTRA LIKE '%INVISIBLE%' AND EXTRA NOT REGEXP 'VIRTUAL|STORED') THEN
      CALL _fail('cannot replace a table with INVISIBLE columns, the export does not hold them');
    END IF;
  END IF;

  -- the statement
  SET v_fields = IF(v_format = 'csv',
                    ' FIELDS TERMINATED BY '','' OPTIONALLY ENCLOSED BY ''"'' LINES TERMINATED BY ''\\n''', '');
  IF LEFT(v_uri, 3) = 's3-' THEN
    -- Aurora writes the object <uri>.part_00000 (more parts for a large export); the csv export has a header line
    SET v_stmt = CONCAT('LOAD DATA FROM S3 PREFIX ', QUOTE(CONCAT(v_uri, '.part_')), ' INTO TABLE ', v_afq,
                        ' CHARACTER SET utf8mb4', v_fields, IF(v_format = 'csv', ' IGNORE 1 LINES', ''));
  ELSE
    SET v_stmt = CONCAT('LOAD DATA INFILE ', QUOTE(v_uri), ' INTO TABLE ', v_afq, ' CHARACTER SET utf8mb4', v_fields);
  END IF;
  SET p_statement = v_stmt, p_rows = NULL, p_pending = FALSE;
  IF p_dry_run THEN
    CALL _log(p_id, 'restore', 'dry_run', v_stmt, NULL);
  ELSE
    SET SESSION lock_wait_timeout = LEAST(GREATEST(v_lwt, 1), 3600);
    IF p_verify THEN
      SET v_created = TRUE,
          v_hasold = EXISTS (SELECT 1 FROM information_schema.TABLES
                              WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_old);
    END IF;
    SET v_errno = 0, v_emsg = NULL;
    BEGIN
      DECLARE EXIT HANDLER FOR SQLEXCEPTION
        GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_emsg = MESSAGE_TEXT;
      IF v_exists AND NOT p_verify THEN
        SET @partman_q = CONCAT('RENAME TABLE ', v_afq, ' TO ', _qi(v_aschema), '.', _qi(v_old));
        PREPARE partman_q FROM @partman_q;
        EXECUTE partman_q;
        DEALLOCATE PREPARE partman_q;
        SET v_hasold = TRUE;
      END IF;
      IF NOT p_verify THEN
        SET @partman_q = CONCAT('CREATE TABLE ', v_afq, ' LIKE ', v_fq);
        PREPARE partman_q FROM @partman_q;
        EXECUTE partman_q;
        DEALLOCATE PREPARE partman_q;
        SET v_created = TRUE;
        IF EXISTS (SELECT 1 FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive AND PARTITION_NAME IS NOT NULL) THEN
          SET @partman_q = CONCAT('ALTER TABLE ', v_afq, ' REMOVE PARTITIONING');
          PREPARE partman_q FROM @partman_q;
          EXECUTE partman_q;
          DEALLOCATE PREPARE partman_q;
        END IF;
        SET @partman_q = CONCAT('ALTER TABLE ', v_afq, ' COMMENT = ',
              QUOTE(CONCAT((SELECT LEFT(TABLE_COMMENT, 1000) FROM information_schema.TABLES
                             WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive), ' [partman:restored][partman:pending]')));
        PREPARE partman_q FROM @partman_q;
        EXECUTE partman_q;
        DEALLOCATE PREPARE partman_q;
        SET v_step = 1;
        SET @partman_q = v_stmt;
        PREPARE partman_q FROM @partman_q;
        EXECUTE partman_q;
        DEALLOCATE PREPARE partman_q;
      END IF;
      SET v_step = 2;
      SET @partman_rows = NULL;
      SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_rows FROM ', v_afq);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      SET v_count = @partman_rows;
    END;
    -- Runs after success and after failure; a failed PREPARE leaves nothing to deallocate, so errors are ignored.
    BEGIN
      DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
      DEALLOCATE PREPARE partman_q;
      SET @partman_q = NULL;
    END;

    IF v_errno = 1295 AND v_step = 1 THEN
      -- LOAD DATA is not allowed in a routine here: keep the empty table, the client loads it and calls verify
      SET SESSION lock_wait_timeout = v_old_lwt;
      SET p_pending = TRUE;
      CALL _log(p_id, 'restore', 'skip', v_stmt,
                CONCAT('table ', v_aschema, '.', v_archive, ' created empty: run the statement, then restore_partition with verify'));
    ELSEIF v_errno = 0 AND v_count = v_expected THEN
      BEGIN
        -- when this fails the mark stays: retention then refuses the table, nothing is lost
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
        SET @partman_q = CONCAT('ALTER TABLE ', v_afq, ' COMMENT = ',
              QUOTE(REPLACE((SELECT TABLE_COMMENT FROM information_schema.TABLES
                              WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive), '[partman:pending]', '')));
        PREPARE partman_q FROM @partman_q;
        EXECUTE partman_q;
        DEALLOCATE PREPARE partman_q;
        SET @partman_q = NULL;
      END;
      IF v_hasold THEN
        BEGIN
          DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
          SET @partman_q = CONCAT('DROP TABLE ', _qi(v_aschema), '.', _qi(v_old));
          PREPARE partman_q FROM @partman_q;
          EXECUTE partman_q;
          DEALLOCATE PREPARE partman_q;
          SET @partman_q = NULL;
        END;
      END IF;
      SET SESSION lock_wait_timeout = v_old_lwt;
      SET p_rows = v_count;
      CALL _log(p_id, 'restore', 'ok', v_stmt,
                CONCAT('restored ', v_count, ' rows into ', v_aschema, '.', v_archive, ' from ', v_uri));
    ELSE
      -- undo: drop the table this call created, put a replaced one back; nothing partial stays
      BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
        IF v_created THEN
          SET @partman_q = CONCAT('DROP TABLE IF EXISTS ', v_afq);
          PREPARE partman_q FROM @partman_q;
          EXECUTE partman_q;
          DEALLOCATE PREPARE partman_q;
        END IF;
        IF v_hasold THEN
          SET @partman_q = CONCAT('RENAME TABLE ', _qi(v_aschema), '.', _qi(v_old), ' TO ', v_afq);
          PREPARE partman_q FROM @partman_q;
          EXECUTE partman_q;
          DEALLOCATE PREPARE partman_q;
        END IF;
        SET @partman_q = NULL;
      END;
      SET SESSION lock_wait_timeout = v_old_lwt;
      IF v_errno <> 0 THEN
        SET v_emsg = CONCAT('errno ', v_errno, ': ', v_emsg);
        CALL _log(p_id, 'restore', 'error', v_stmt, CONCAT(p_partition, ' not restored: ', v_emsg));
        CALL _fail(CONCAT('restore failed ', v_emsg));
      END IF;
      CALL _log(p_id, 'restore', 'error', v_stmt,
                CONCAT(p_partition, ' not restored: table ', v_count, ', manifest ', v_expected));
      CALL _fail(CONCAT('restore row count differs: table ', v_count, ', manifest ', v_expected));
    END IF;
  END IF;
END$$

DELIMITER ;
