DROP PROCEDURE IF EXISTS _retention_apply;

DELIMITER $$

-- Retention for one managed table, with explicit values: the partitions that expired are dropped, or
-- exchanged into archive tables (p_keep = 1). The last partition before pmax (the last one, without pmax) is never removed.
-- Used by _maintain_core (through _maintain_one) with the configured values and by _drop_partition (behind
-- drop_partition_time and drop_partition_id) with the ones the caller gave. Nothing in part_config changes.
--   p_retention   time: interval '<n> <unit>'; id: an integer in a string
--   p_keep        1 = EXCHANGE into archive tables, 0 = DROP PARTITION
--   p_rschema     schema for archive tables; NULL = the schema of the table
--   p_keep_index  0 = drop the secondary indexes of archive tables
--   p_i_max       id tables: MAX(control column), NULL when the table is empty (nothing expires then)
--   p_ref         time tables: the time "now" stands for in the cut-off; NULL = the current time
--   p_reuse       time tables: 1 = _partition_decoded is already current, skip the second read of bounds
--   p_failed      OUT: 1 when a statement failed (it is in part_log)
-- The caller sets lock_wait_timeout and, for a TIMESTAMP table, the time zone of the table (_tz_enter).
-- Partition names are never split on a separator: a name may hold a comma (a backtick-quoted name on an adopted
-- table). v_dropq is the ready quoted list for DROP PARTITION; v_drop is a list of HEX(name) for the archive
-- loop, decoded one by one (HEX has no comma). group_concat_max_len is raised here so no list is cut.
CREATE PROCEDURE _retention_apply(IN p_id INT UNSIGNED, IN p_retention VARCHAR(32), IN p_keep TINYINT,
                                  IN p_rschema VARCHAR(64), IN p_keep_index TINYINT, IN p_i_max BIGINT,
                                  IN p_ref DATETIME, IN p_dry_run BOOL, IN p_reuse BOOL, OUT p_failed BOOL)
BEGIN
  DECLARE v_schema, v_table, v_rschema, v_part, v_aschema, v_aname VARCHAR(64);
  DECLARE v_archive VARCHAR(200);
  DECLARE v_ptype, v_runit VARCHAR(8);
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch VARCHAR(16);
  DECLARE v_retention VARCHAR(32);
  DECLARE v_keep, v_keepidx, v_haspmax TINYINT;
  DECLARE v_rn, v_nparts, v_last, v_i_max, v_i_cut, v_inst, v_base BIGINT;
  DECLARE v_fq, v_afq, v_idx, v_msg TEXT;
  DECLARE v_sql, v_drop, v_dropq, v_cand, v_rest LONGTEXT;
  DECLARE v_srcsig TEXT;  -- column signature of the source table, built once before the archive loop
  DECLARE v_t_cut DATETIME;
  DECLARE v_sn BIGINT;
  DECLARE v_ok, v_failed, v_aexists, v_arows, v_prows, v_resume BOOL DEFAULT FALSE;
  DECLARE v_keepix VARCHAR(64);
  DECLARE v_acomment VARCHAR(2048);
  DECLARE v_try, v_retries, v_sleep INT UNSIGNED;
  DECLARE v_errno INT;

  SELECT table_schema, table_name, partition_type, partition_method, epoch, has_pmax, sub_partitions
    INTO v_schema, v_table, v_ptype, v_pm, v_epoch, v_haspmax, v_sn
    FROM part_config WHERE id = p_id;
  SET v_fq = CONCAT(_qi(v_schema), '.', _qi(v_table)),
      v_retention = p_retention, v_keep = p_keep, v_rschema = p_rschema,
      v_keepidx = p_keep_index, v_i_max = p_i_max;

  IF @@SESSION.group_concat_max_len < 16777216 THEN
    SET SESSION group_concat_max_len = 16777216;
  END IF;
  CALL _parse_interval(v_ptype, v_retention, v_rn, v_runit);
  IF v_ptype = 'time' THEN
    SET v_t_cut = _time_add(COALESCE(p_ref, _time_now(v_pm)), -v_rn, v_runit);
    -- bounds decoded once into _partition_decoded (no statistics: p_stats = 0); pmax has a NULL upper_t and is
    -- never expired. The partition count comes from that same read, one row per partition.
    -- p_reuse = 1: the caller guarantees _partition_decoded is current (same layout, same session time zone)
    IF NOT p_reuse THEN
      CALL _decode_bounds(p_id, 0);
    END IF;
    SET v_nparts = (SELECT COUNT(*) FROM _partition_decoded);
    -- the last partition before pmax stays; without pmax (has_pmax = 0) the last partition stays
    SET v_last = v_nparts - IF(v_haspmax, 2, 1);
    SELECT GROUP_CONCAT(HEX(name) ORDER BY pos),
           GROUP_CONCAT(_qi(name) ORDER BY pos SEPARATOR ', ')
      INTO v_drop, v_dropq
      FROM _partition_decoded
     WHERE pos <= v_last AND upper_t <= v_t_cut;
  ELSEIF v_i_max IS NOT NULL THEN
    -- One read of information_schema: one row per partition (with subpartitions it has one per subpartition)
    -- goes into a small session table; the count and the lists come from that table.
    DROP TEMPORARY TABLE IF EXISTS _retention_parts;
    CREATE TEMPORARY TABLE _retention_parts (
      pos  INT NOT NULL PRIMARY KEY,
      name VARCHAR(64) CHARACTER SET utf8mb4 NOT NULL,
      descr TEXT NULL
    );
    INSERT INTO _retention_parts (pos, name, descr)
    SELECT PARTITION_ORDINAL_POSITION, PARTITION_NAME, PARTITION_DESCRIPTION
      FROM information_schema.PARTITIONS
     WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table AND PARTITION_NAME IS NOT NULL
       AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1);
    SET v_nparts = (SELECT COUNT(*) FROM _retention_parts);
    SET v_last = v_nparts - IF(v_haspmax, 2, 1);
    SET v_i_cut = v_i_max - v_rn;
    -- the CASE keeps the CAST off MAXVALUE (the last row), which is never expired
    SELECT GROUP_CONCAT(HEX(name) ORDER BY pos),
           GROUP_CONCAT(_qi(name) ORDER BY pos SEPARATOR ', ')
      INTO v_drop, v_dropq
      FROM _retention_parts
     WHERE pos <= v_last
       AND CASE WHEN pos <= v_last
                THEN CAST(descr AS SIGNED) + IF(v_pm = 'list_columns', 1, 0) END <= v_i_cut;
    DROP TEMPORARY TABLE _retention_parts;
  END IF;

  IF v_drop IS NOT NULL AND NOT v_keep THEN
    SET v_sql = CONCAT('ALTER TABLE ', v_fq, ' DROP PARTITION ', v_dropq);
    CALL _exec(p_id, 'retention', v_sql, p_dry_run, v_ok, v_msg);
    IF NOT v_ok THEN
      SET v_failed = TRUE;
    END IF;
  ELSEIF v_drop IS NOT NULL AND v_sn IS NOT NULL THEN
    -- EXCHANGE PARTITION needs a partition without subpartitions: error 1734 on a subpartitioned table
    SET v_failed = TRUE;
    CALL _log(p_id, 'retention', 'error', NULL,
              'retention_keep_table = 1 cannot work with subpartitions (EXCHANGE is refused); set it to 0');
  ELSEIF v_drop IS NOT NULL THEN
    -- EXCHANGE PARTITION is refused on a table with columns added or dropped INSTANT. The column
    -- TOTAL_ROW_VERSIONS exists from MySQL 8.0.29; INNODB_TABLES names partitions 'schema/table#p#name'.
    SET v_inst = 0;
    IF EXISTS (SELECT 1 FROM information_schema.COLUMNS
                WHERE TABLE_SCHEMA = 'information_schema' AND TABLE_NAME = 'INNODB_TABLES'
                  AND COLUMN_NAME = 'TOTAL_ROW_VERSIONS') THEN
      BEGIN
        -- no PROCESS privilege: not detected, and EXCHANGE then reports its own error
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET @partman_flag = 0;
        SET @partman_flag = 0;
        -- NAME is in InnoDB's filename encoding (space = @0020, dash = @002d); a partition is
        -- 'schema/table#p#name' and a subpartition adds '#sp#name', so the prefix is all that is compared.
        -- NULL (a name _innodb_name cannot encode): not detected, as without PROCESS.
        SET v_sql = LOWER(CONCAT(_innodb_name(v_schema), '/', _innodb_name(v_table)));
        IF v_sql IS NOT NULL THEN
          SET @partman_q = CONCAT('SELECT COALESCE(MAX(TOTAL_ROW_VERSIONS), 0) INTO @partman_flag ',
                                  'FROM information_schema.INNODB_TABLES WHERE LOWER(LEFT(NAME, ',
                                  CHAR_LENGTH(v_sql), ')) = ', QUOTE(v_sql), ' AND (CHAR_LENGTH(NAME) = ',
                                  CHAR_LENGTH(v_sql), ' OR SUBSTRING(NAME, ', CHAR_LENGTH(v_sql) + 1,
                                  ', 3) = ''#p#'')');
          PREPARE partman_q FROM @partman_q;
          EXECUTE partman_q;
          DEALLOCATE PREPARE partman_q;
        END IF;
      END;
      SET v_inst = COALESCE(@partman_flag, 0);
    END IF;

    IF v_inst > 0 THEN
      CALL _log(p_id, 'retention', 'alert', NULL,
                CONCAT('retention_keep_table = 1 needs EXCHANGE PARTITION, which MySQL refuses on a table with ',
                       'columns added or dropped with ALGORITHM=INSTANT (TOTAL_ROW_VERSIONS = ', v_inst, '). ',
                       'Retention skipped; rebuild the table (ALTER TABLE ... ENGINE=InnoDB) or set ',
                       'retention_keep_table = 0'));
    ELSE
      SET v_aschema = COALESCE(v_rschema, v_schema);
      -- Dictionary reads once for the whole backlog, not once per partition: the archive names of the whole
      -- drop list go into a hex list, one query on information_schema.TABLES finds which of them exist (into a
      -- session table, compared in lower case; a hit is confirmed by the exact lookup in the loop), and the
      -- column signature of the source table is built once, only when an archive table exists already.
      SET v_cand = ',', v_rest = v_drop;
      names: WHILE v_rest <> '' DO
        SET v_part = CONVERT(UNHEX(SUBSTRING_INDEX(v_rest, ',', 1)) USING utf8mb4);
        SET v_rest = IF(LOCATE(',', v_rest) > 0, SUBSTRING(v_rest, LOCATE(',', v_rest) + 1), '');
        SET v_archive = CONCAT(v_table, '_', v_part);
        IF CHAR_LENGTH(v_archive) > 64 THEN
          SET v_archive = LEFT(CONCAT(LEFT(v_table, GREATEST(64 - CHAR_LENGTH(v_part) - 10, 0)), '_',
                                      LEFT(SHA2(CONCAT(v_schema, '.', v_table), 256), 8), '_', v_part), 64);
        END IF;
        SET v_cand = CONCAT(v_cand, HEX(LOWER(CONVERT(v_archive USING utf8mb4))), ',');
      END WHILE names;
      DROP TEMPORARY TABLE IF EXISTS _retention_arch;
      CREATE TEMPORARY TABLE _retention_arch (hx VARCHAR(512) NOT NULL PRIMARY KEY);
      INSERT INTO _retention_arch (hx)
      SELECT HEX(LOWER(CONVERT(TABLE_NAME USING utf8mb4)))
        FROM information_schema.TABLES
       WHERE TABLE_SCHEMA = v_aschema
         AND LOCATE(CONCAT(',', HEX(LOWER(CONVERT(TABLE_NAME USING utf8mb4))), ','), v_cand) > 0;
      SET v_srcsig = NULL;
      SET v_base = COALESCE((SELECT MAX(id) FROM part_log), 0);
      IF EXISTS (SELECT 1 FROM _retention_arch) THEN
        SET v_srcsig = (SELECT GROUP_CONCAT(CONCAT(COLUMN_NAME, ' ', COLUMN_TYPE) ORDER BY ORDINAL_POSITION SEPARATOR ',')
                          FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table);
      END IF;
      archive: WHILE v_drop <> '' DO
        SET v_part = CONVERT(UNHEX(SUBSTRING_INDEX(v_drop, ',', 1)) USING utf8mb4);
        SET v_drop = IF(LOCATE(',', v_drop) > 0, SUBSTRING(v_drop, LOCATE(',', v_drop) + 1), '');
        -- <table>_<partition>; when longer than 64: <table prefix>_<8 hex of SHA2(schema.table, 256)>_<partition>
        SET v_archive = CONCAT(v_table, '_', v_part);
        IF CHAR_LENGTH(v_archive) > 64 THEN
          SET v_archive = LEFT(CONCAT(LEFT(v_table, GREATEST(64 - CHAR_LENGTH(v_part) - 10, 0)), '_',
                                      LEFT(SHA2(CONCAT(v_schema, '.', v_table), 256), 8), '_', v_part), 64);
        END IF;
        SET v_afq = CONCAT(_qi(v_aschema), '.', _qi(v_archive));

        -- An archive table left by an interrupted run is reused when empty; never overwritten.
        SET v_aexists = EXISTS (SELECT 1 FROM _retention_arch
                                 WHERE hx = HEX(LOWER(CONVERT(v_archive USING utf8mb4))));
        IF v_aexists THEN
          SET v_aexists = EXISTS (SELECT 1 FROM information_schema.TABLES
                                   WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive);
        END IF;
        SET v_arows = FALSE, v_prows = FALSE, v_resume = FALSE;
        IF v_aexists THEN
          SET @partman_flag = 0;
          SET @partman_q = CONCAT('SELECT EXISTS (SELECT 1 FROM ', v_afq, ' LIMIT 1) INTO @partman_flag');
          PREPARE partman_q FROM @partman_q;
          EXECUTE partman_q;
          DEALLOCATE PREPARE partman_q;
          SET v_arows = @partman_flag;
          SET @partman_flag = 0;
          SET @partman_q = CONCAT('SELECT EXISTS (SELECT 1 FROM ', v_fq, ' PARTITION (', _qi(v_part),
                                  ') LIMIT 1) INTO @partman_flag');
          PREPARE partman_q FROM @partman_q;
          EXECUTE partman_q;
          DEALLOCATE PREPARE partman_q;
          SET v_prows = @partman_flag;
          -- rows in the archive and none in the partition: the run stopped after EXCHANGE when the archive has
          -- the columns of the table (EXCHANGE needs them identical); another table keeps its indexes
          SET v_resume = v_arows AND NOT v_prows AND
              (SELECT GROUP_CONCAT(CONCAT(COLUMN_NAME, ' ', COLUMN_TYPE) ORDER BY ORDINAL_POSITION SEPARATOR ',')
                 FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive)
              <=> v_srcsig;
        END IF;

        IF v_aexists AND v_arows AND v_prows THEN
          SET v_failed = TRUE;
          CALL _log(p_id, 'retention', 'error', NULL,
                    CONCAT('archive table ', v_afq, ' already exists and holds rows; partition ', v_part,
                           ' not archived; rename that table'));
          ITERATE archive;
        END IF;

        -- restore_partition marks the table it creates (see _restore_one)
        SET v_acomment = IF(v_aexists AND NOT v_arows,
                            (SELECT TABLE_COMMENT FROM information_schema.TABLES
                              WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive), NULL);
        IF v_acomment LIKE '%[partman:pending]%' THEN
          SET v_failed = TRUE;
          CALL _log(p_id, 'retention', 'error', NULL,
                    CONCAT('archive table ', v_afq, ' waits for a restore; partition ', v_part,
                           ' not archived; finish the restore with verify, or drop that table'));
          ITERATE archive;
        END IF;

        SET v_ok = TRUE;
        IF NOT v_aexists THEN
          CALL _exec(p_id, 'retention', CONCAT('CREATE TABLE ', v_afq, ' LIKE ', v_fq), p_dry_run, v_ok, v_msg);
          IF v_ok THEN
            CALL _exec(p_id, 'retention', CONCAT('ALTER TABLE ', v_afq, ' REMOVE PARTITIONING'),
                       p_dry_run, v_ok, v_msg);
          END IF;
        ELSEIF NOT v_arows THEN
          IF EXISTS (SELECT 1 FROM information_schema.PARTITIONS
                      WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive AND PARTITION_NAME IS NOT NULL) THEN
            CALL _exec(p_id, 'retention', CONCAT('ALTER TABLE ', v_afq, ' REMOVE PARTITIONING'),
                       p_dry_run, v_ok, v_msg);
          END IF;
        END IF;
        -- An archive table of this name was exported before, and the partition came back since with other rows. The
        -- warm drop would compare only a row count with that old manifest row, so the table is marked as not exported.
        -- Before the EXCHANGE: without the mark nothing is exchanged. The old export stays, it may be the only copy.
        IF v_ok AND NOT v_arows AND EXISTS (SELECT 1 FROM part_export
                                             WHERE parent_schema = v_schema AND parent_table = v_table
                                               AND partition_name = v_part AND status = 'verified'
                                               AND archive_schema = v_aschema AND archive_table = v_archive) THEN
          SET v_acomment = COALESCE(v_acomment, (SELECT TABLE_COMMENT FROM information_schema.TABLES
                                                  WHERE TABLE_SCHEMA = v_schema AND TABLE_NAME = v_table), '');
          IF v_acomment NOT LIKE '%[partman:unexported]%' THEN
            SET v_acomment = CONCAT(LEFT(v_acomment, 1900), ' [partman:unexported]');
            CALL _exec(p_id, 'retention', CONCAT('ALTER TABLE ', v_afq, ' COMMENT = ', QUOTE(v_acomment)),
                       p_dry_run, v_ok, v_msg);
          END IF;
          IF v_ok AND NOT p_dry_run THEN
            CALL _log(p_id, 'retention', 'alert', NULL,
                      CONCAT('partition ', v_part, ' was exported before and came back with other rows; ', v_afq,
                             ' is marked [partman:unexported] and is neither exported nor dropped by partman'));
          END IF;
        END IF;
        -- archive holding rows and an empty partition: the run stopped after EXCHANGE, only the DROP is left
        IF v_ok AND NOT v_arows THEN
          CALL _exec(p_id, 'retention', CONCAT('ALTER TABLE ', v_fq, ' EXCHANGE PARTITION ', _qi(v_part),
                                               ' WITH TABLE ', v_afq), p_dry_run, v_ok, v_msg);
          -- the table held a restored copy and now holds the partition: without the mark the cold tier treats it as
          -- any archive table. After the EXCHANGE, so that an empty table is never up for export.
          IF v_ok AND v_acomment LIKE '%[partman:restored]%' THEN
            CALL _exec(p_id, 'retention', CONCAT('ALTER TABLE ', v_afq, ' COMMENT = ',
                       QUOTE(REPLACE(v_acomment, '[partman:restored]', ''))), p_dry_run, v_ok, v_msg);
            IF NOT v_ok THEN
              SET v_failed = TRUE, v_ok = TRUE;
            END IF;
          END IF;
        END IF;
        IF v_ok AND p_dry_run THEN
          CALL _exec(p_id, 'retention', CONCAT('ALTER TABLE ', v_fq, ' DROP PARTITION ', _qi(v_part)),
                     p_dry_run, v_ok, v_msg);
        ELSEIF v_ok THEN
          -- Writers can fill the partition after the EXCHANGE, and DROP PARTITION would destroy those rows. So
          -- it is read again before every attempt, which _exec cannot do: its retry loop, repeated here.
          -- The locking read waits for an uncommitted insert. A short window before the DROP remains.
          SET v_retries = LEAST(COALESCE((SELECT lock_retries FROM part_config WHERE id = p_id), 3), 100),
              v_sleep = LEAST(COALESCE((SELECT lock_retry_sleep FROM part_config WHERE id = p_id), 2), 3600),
              v_try = 0, v_sql = CONCAT('ALTER TABLE ', v_fq, ' DROP PARTITION ', _qi(v_part));
          attempt: LOOP
            SET v_try = v_try + 1, v_errno = 0, v_msg = NULL, @partman_flag = 0;
            BEGIN
              -- a partition that cannot be read counts as not empty
              DECLARE EXIT HANDLER FOR SQLEXCEPTION SET @partman_flag = 1;
              -- no row: the condition must not reach the NOT FOUND handler of a caller's cursor
              DECLARE CONTINUE HANDLER FOR NOT FOUND BEGIN END;
              SET @partman_q = CONCAT('SELECT 1 INTO @partman_flag FROM ', v_fq, ' PARTITION (', _qi(v_part),
                                      ') LIMIT 1 LOCK IN SHARE MODE');
              PREPARE partman_q FROM @partman_q;
              EXECUTE partman_q;
              DEALLOCATE PREPARE partman_q;
            END;
            IF @partman_flag = 1 THEN
              SET v_ok = FALSE;
              CALL _log(p_id, 'retention', 'error', NULL,
                        CONCAT('partition ', v_part, ' not dropped: rows written after EXCHANGE (or unreadable); ',
                               'move them into ', v_afq));
              LEAVE attempt;
            END IF;
            BEGIN
              DECLARE EXIT HANDLER FOR SQLEXCEPTION
                GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
              SET @partman_ddl = v_sql;
              PREPARE partman_ddl FROM @partman_ddl;
              EXECUTE partman_ddl;
            END;
            BEGIN
              DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
              DEALLOCATE PREPARE partman_ddl;
              SET @partman_ddl = NULL;
            END;
            IF v_errno = 0 THEN
              CALL _log(p_id, 'retention', 'ok', v_sql, NULL);
              LEAVE attempt;
            ELSEIF v_errno IN (1205, 1213) AND v_try <= v_retries THEN
              CALL _log(p_id, 'retention', 'retry', v_sql,
                        CONCAT('attempt ', v_try, ', errno ', v_errno, ': ', v_msg));
              DO SLEEP(v_sleep);
            ELSE
              SET v_ok = FALSE;
              CALL _log(p_id, 'retention', 'error', v_sql,
                        CONCAT('attempt ', v_try, ', errno ', v_errno, ': ', v_msg));
              LEAVE attempt;
            END IF;
          END LOOP;
        END IF;
        IF NOT v_ok THEN
          -- one bad archive table does not block the later partitions, as the ITERATE above for a table with
          -- rows; a partition is dropped only after its own EXCHANGE, and dropping a later RANGE partition
          -- leaves the bounds of the earlier ones as they are
          SET v_failed = TRUE;
          -- except a lock that outlasted its retries: each later partition would wait as long again, with the
          -- application queries queued behind it. They are left for the next run.
          IF (SELECT message FROM part_log WHERE id > v_base AND config_id = p_id AND action = 'retention'
                 AND status = 'error' ORDER BY id DESC LIMIT 1) LIKE '%, errno 1205:%' THEN
            LEAVE archive;
          END IF;
          ITERATE archive;
        END IF;

        -- retention_keep_index = 0: secondary indexes of the archive go, the primary key stays; so does one index
        -- that starts with the AUTO_INCREMENT column when the primary key does not (error 1075 otherwise)
        IF NOT v_keepidx AND (NOT v_arows OR v_resume) THEN
          SET v_keepix = (SELECT s.INDEX_NAME FROM information_schema.STATISTICS AS s
                           WHERE s.TABLE_SCHEMA = IF(v_aexists, v_aschema, v_schema)
                             AND s.TABLE_NAME = IF(v_aexists, v_archive, v_table) AND s.SEQ_IN_INDEX = 1
                             AND s.COLUMN_NAME = (SELECT c.COLUMN_NAME FROM information_schema.COLUMNS AS c
                                                   WHERE c.TABLE_SCHEMA = v_schema AND c.TABLE_NAME = v_table
                                                     AND c.EXTRA LIKE '%auto_increment%')
                           ORDER BY s.INDEX_NAME <> 'PRIMARY', s.INDEX_NAME LIMIT 1);
          SET v_idx = (SELECT GROUP_CONCAT(DISTINCT CONCAT('DROP INDEX ', _qi(INDEX_NAME))
                                           ORDER BY INDEX_NAME SEPARATOR ', ')
                         FROM information_schema.STATISTICS
                        WHERE TABLE_SCHEMA = IF(v_aexists, v_aschema, v_schema)
                          AND TABLE_NAME = IF(v_aexists, v_archive, v_table)
                          AND INDEX_NAME NOT IN ('PRIMARY', COALESCE(v_keepix, 'PRIMARY')));
          IF v_idx IS NOT NULL THEN
            CALL _exec(p_id, 'retention', CONCAT('ALTER TABLE ', v_afq, ' ', v_idx), p_dry_run, v_ok, v_msg);
            IF NOT v_ok THEN
              SET v_failed = TRUE;
            END IF;
          END IF;
        END IF;
      END WHILE archive;
      DROP TEMPORARY TABLE IF EXISTS _retention_arch;
    END IF;
  END IF;

  SET p_failed = v_failed;
END$$

DELIMITER ;
