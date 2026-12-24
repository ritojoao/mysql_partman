DROP PROCEDURE IF EXISTS _export_pending_core;

DELIMITER $$

-- Export every archive table of one managed table that has no verified manifest row of an archive table (any format;
-- an export of the live partition does not count), with the
-- table's export_target and export_format. Behind export_pending and the maintenance step. An archive table is a base table
-- in the archive schema whose name _archive_name gives for a partition name and whose columns equal those
-- of the managed table. A table that restore_partition created ('[partman:restored]' in its comment, loaded or still
-- waiting for its load) is skipped: its export would replace the manifest of the good file. So is a saved original
-- (<name>_mpmold). A manifest row that is not verified is replaced (overwrite). A failed or refused export sets p_failed
-- and does not stop the next partitions. The caller holds partman.maintenance when it needs it.
CREATE PROCEDURE _export_pending_core(IN p_id INT UNSIGNED, IN p_dry_run BOOL, OUT p_failed BOOL)
BEGIN
  DECLARE v_schema, v_table, v_aschema, v_part, v_aname VARCHAR(64);
  DECLARE v_target VARCHAR(512);
  DECLARE v_format VARCHAR(8);
  DECLARE v_pat VARCHAR(12);
  DECLARE v_sig LONGTEXT;
  DECLARE v_status VARCHAR(16);
  DECLARE v_msg TEXT;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;
  DECLARE v_errno INT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET SESSION group_concat_max_len = v_old_gcml;
    RESIGNAL;
  END;

  SET p_failed = FALSE;
  SELECT table_schema, table_name, COALESCE(NULLIF(retention_schema, ''), table_schema), export_target, export_format
    INTO v_schema, v_table, v_aschema, v_target, v_format FROM part_config WHERE id = p_id;
  IF v_target IS NOT NULL AND v_target <> '' THEN
    SET SESSION group_concat_max_len = 1048576;
    SET v_pat = CONCAT('_', LEFT(SHA2(CONCAT(v_schema, '.', v_table), 256), 8), '_');
    SET v_sig = (SELECT GROUP_CONCAT(CONCAT(COLUMN_NAME, ' ', COLUMN_TYPE) ORDER BY ORDINAL_POSITION SEPARATOR ',')
                   FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table);
    DROP TEMPORARY TABLE IF EXISTS _export_arch;
    CREATE TEMPORARY TABLE _export_arch (part VARCHAR(64) NOT NULL PRIMARY KEY);
    INSERT IGNORE INTO _export_arch (part)
    SELECT c.cand
      FROM (SELECT CONVERT(t.TABLE_NAME USING utf8mb4) AS tn,
                   SUBSTRING(CONVERT(t.TABLE_NAME USING utf8mb4), CHAR_LENGTH(v_table) + 2) AS cand
              FROM information_schema.TABLES AS t
             WHERE t.TABLE_SCHEMA = v_aschema AND t.TABLE_TYPE = 'BASE TABLE'
               AND LEFT(CONVERT(t.TABLE_NAME USING utf8mb4), CHAR_LENGTH(v_table) + 1) = CONCAT(v_table, '_')
            UNION ALL
            SELECT CONVERT(t.TABLE_NAME USING utf8mb4),
                   SUBSTRING(CONVERT(t.TABLE_NAME USING utf8mb4), LOCATE(v_pat, CONVERT(t.TABLE_NAME USING utf8mb4)) + 10)
              FROM information_schema.TABLES AS t
             WHERE t.TABLE_SCHEMA = v_aschema AND t.TABLE_TYPE = 'BASE TABLE'
               AND LOCATE(v_pat, CONVERT(t.TABLE_NAME USING utf8mb4)) > 1) AS c
     WHERE c.cand <> '' AND CHAR_LENGTH(c.cand) <= 64 AND RIGHT(c.cand, 7) <> '_mpmold'
       AND _archive_name(v_schema, v_table, c.cand) = c.tn;
    next_part: LOOP
      SET v_part = (SELECT MIN(part) FROM _export_arch);
      IF v_part IS NULL THEN
        LEAVE next_part;
      END IF;
      DELETE FROM _export_arch WHERE part = v_part;
      IF NOT EXISTS (SELECT 1 FROM part_export
                      WHERE parent_schema = v_schema AND parent_table = v_table AND partition_name = v_part
                        AND status = 'verified' AND archive_table IS NOT NULL) THEN
        -- One table at a time and no function on TABLE_NAME: the server reads the columns of that table only.
        SET v_aname = _archive_name(v_schema, v_table, v_part);
        IF (SELECT GROUP_CONCAT(CONCAT(COLUMN_NAME, ' ', COLUMN_TYPE) ORDER BY ORDINAL_POSITION SEPARATOR ',')
              FROM information_schema.COLUMNS
             WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_aname) <=> v_sig
           AND NOT EXISTS (SELECT 1 FROM information_schema.TABLES
                            WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_aname
                              AND TABLE_COMMENT LIKE '%[partman:restored]%') THEN
          BEGIN
            DECLARE EXIT HANDLER FOR SQLEXCEPTION
            BEGIN
              GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
              SET p_failed = TRUE;
              CALL _log(p_id, 'export', 'error', NULL, CONCAT(v_part, ' not exported: errno ', v_errno, ': ', v_msg));
            END;
            CALL _export_one(p_id, v_part, v_target, v_format, p_dry_run,
                             EXISTS (SELECT 1 FROM part_export
                                      WHERE parent_schema = v_schema AND parent_table = v_table AND partition_name = v_part
                                        AND format = v_format), v_status, v_msg);
            IF v_status = 'failed' THEN
              SET p_failed = TRUE;
            END IF;
          END;
        END IF;
      END IF;
    END LOOP;
    SET SESSION group_concat_max_len = v_old_gcml;
    DROP TEMPORARY TABLE IF EXISTS _export_arch;
  END IF;
END$$

DELIMITER ;
