DROP PROCEDURE IF EXISTS _run_maintenance;

DELIMITER $$

-- The engine behind run_maintenance, run_maintenance_table and run_maintenance_proc.
--   p_table    'schema.table', quoted or not (ignores automatic_maintenance), or NULL = every table with automatic_maintenance = 1
--   p_analyze  1/0 or NULL = follow the setting; any other value is refused
--   p_wait     seconds to sleep between tables; NULL = setting maintenance_wait; a larger value counts as 3600
--   p_schema   with p_table NULL: only the tables of this schema (NULL = every schema); a schema without managed
--              tables is no error, the run has nothing to do
-- Tables run ordered by maintenance_order (NULL last), then schema and name. Every part_log row of a call
-- carries one run_id. A dry run returns the plan as a result set (action, statement, message); the errors and
-- alerts of the run are listed too (statement is NULL, message has the text), and so are the tables skipped
-- because a partition_data_proc or undo_partition_proc has not finished, so a table that will do nothing shows why.
-- Returns at once, logging one 'skipped' row, while setting skip_read_only is on and the server is read only
-- (read_only, super_read_only or innodb_read_only) or is a Group Replication member that is not PRIMARY (_skip_reason).
-- If another run holds GET_LOCK('partman.maintenance'), it logs one 'skip' row and returns (a dry run then
-- returns no rows). A run for all schemas or one table does not wait for the lock; a run for one schema (the
-- per-schema event) waits up to setting schema_lock_wait seconds first (60 by default; 0 = skip at once, a value
-- that is not a number or is missing = 60, a larger value counts as 3600), so one schema's event is not skipped because another one runs.
-- The lock and the session values are released and restored also when a statement fails.
-- A run over every table (not a dry run) ends by purging part_log rows older than setting log_retention_days,
-- at most 10000 rows per call.
-- With setting raise_on_error = 'on' (no row by default: off), a run (not a dry run) in which a table logged an
-- error raises after all tables ran and the lock is released, so a cron or CI job sees a non-zero exit status.
CREATE PROCEDURE _run_maintenance(IN p_table VARCHAR(261), IN p_analyze TINYINT, IN p_dry_run BOOL,
                                  IN p_wait DECIMAL(10,3), IN p_schema VARCHAR(64))
proc: BEGIN
  DECLARE v_done BOOL DEFAULT FALSE;
  DECLARE v_first BOOL DEFAULT TRUE;
  DECLARE v_id INT UNSIGNED;
  DECLARE v_run BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_dry BOOL DEFAULT COALESCE(p_dry_run, FALSE);
  DECLARE v_wait DECIMAL(10,3) DEFAULT LEAST(GREATEST(COALESCE(p_wait, CAST(_setting('maintenance_wait') AS DECIMAL(10,3)), 0), 0), 3600);
  DECLARE v_days BIGINT UNSIGNED DEFAULT 0;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_old_gcml BIGINT DEFAULT @@SESSION.group_concat_max_len;
  DECLARE v_locked BOOL DEFAULT FALSE;
  DECLARE v_role VARCHAR(16) DEFAULT NULL;
  DECLARE v_skip VARCHAR(255) DEFAULT NULL;
  DECLARE v_lock_wait INT DEFAULT 0;
  DECLARE v_nfail INT UNSIGNED DEFAULT 0;
  DECLARE v_one INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE cur CURSOR FOR
    SELECT id FROM part_config
     WHERE (p_table IS NULL AND automatic_maintenance = 1 AND (p_schema IS NULL OR table_schema = p_schema))
        OR (p_table IS NOT NULL AND id = v_one)
     ORDER BY maintenance_order IS NULL, maintenance_order, table_schema, table_name;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF v_locked THEN
      DO RELEASE_LOCK('partman.maintenance');
    END IF;
    SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;
    SET @partman_run_id = NULL;
    RESIGNAL;
  END;

  IF p_analyze IS NOT NULL AND p_analyze NOT IN (0, 1) THEN
    CALL _fail('analyze must be 0, 1 or NULL');
  END IF;
  IF p_table IS NOT NULL AND v_one IS NULL THEN
    CALL _fail(CONCAT('not managed: ', p_table));
  END IF;

  SET @partman_run_id = NULL;
  IF COALESCE(_setting('skip_read_only'), 'on') = 'on' THEN
    BEGIN
      -- Group Replication: this server's role in the group. No row (not a member), an empty table or no
      -- privilege on it: no decision from the group, the run goes on as on a server without it.
      DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET v_role = NULL;
      -- server_uuid does not exist in MariaDB and a routine that names it fails at CREATE: dynamic SQL, MySQL only
      -- (MariaDB has no Group Replication; the role stays NULL).
      SET v_role = NULL;
      IF _server_flavor() = 'mysql' THEN
        SET @partman_role = NULL;
        -- A scalar subquery, not SELECT ... INTO: no row must not raise NOT FOUND for the cursor handler below.
        SET @partman_q = CONCAT('SET @partman_role = (SELECT MEMBER_ROLE FROM performance_schema.replication_group_members ',
                                'WHERE MEMBER_ID = @@GLOBAL.server_uuid LIMIT 1)');
        PREPARE partman_q FROM @partman_q;
        EXECUTE partman_q;
        DEALLOCATE PREPARE partman_q;
        SET v_role = @partman_role;
      END IF;
    END;
    -- super_read_only and innodb_read_only are read dynamically, on MySQL only (MariaDB: 0)
    SET @partman_sro = 0, @partman_iro = 0;
    IF _server_flavor() = 'mysql' THEN
      SET @partman_q = 'SELECT @@GLOBAL.super_read_only, @@GLOBAL.innodb_read_only INTO @partman_sro, @partman_iro';
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
    END IF;
    SET v_skip = _skip_reason(@@GLOBAL.read_only, @partman_sro, @partman_iro, v_role);
  END IF;
  IF v_skip IS NOT NULL THEN
    BEGIN
      -- super_read_only refuses even this INSERT; then there is nothing to do but return
      DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
      CALL _log(NULL, 'maintenance', 'skipped', NULL, v_skip);
    END;
    IF v_dry THEN
      SELECT action, statement, message FROM part_log WHERE FALSE;
    END IF;
    LEAVE proc;
  END IF;

  IF p_schema IS NOT NULL THEN
    SET v_lock_wait = IF(_setting('schema_lock_wait') REGEXP '^[0-9]{1,18}$', LEAST(CAST(_setting('schema_lock_wait') AS UNSIGNED), 3600), 60);
  END IF;
  IF COALESCE(GET_LOCK('partman.maintenance', v_lock_wait), 0) <> 1 THEN
    CALL _log(NULL, 'maintenance', 'skip', NULL, 'another maintenance run holds the lock');
  ELSE
    SET v_locked = TRUE;
    -- Under the lock, so two runs never share an id.
    SET v_run = (SELECT COALESCE(MAX(run_id), 0) + 1 FROM part_log);
    SET @partman_run_id = v_run;

    OPEN cur;
    tables: LOOP
      FETCH cur INTO v_id;
      IF v_done THEN
        LEAVE tables;
      END IF;
      IF NOT v_first AND v_wait > 0 THEN
        DO SLEEP(v_wait);
      END IF;
      SET v_first = FALSE;
      BEGIN
        -- One broken table must not stop the others.
        DECLARE EXIT HANDLER FOR SQLEXCEPTION
        BEGIN
          GET DIAGNOSTICS CONDITION 1 @partman_errno = MYSQL_ERRNO, @partman_msg = MESSAGE_TEXT;
          CALL _log(v_id, 'maintenance', 'error', NULL, CONCAT('errno ', @partman_errno, ': ', @partman_msg));
          IF NOT v_dry THEN
            UPDATE part_config SET maintenance_last_run = NULL WHERE id = v_id;
          END IF;
        END;
        CALL _maintain_one(v_id, p_analyze, v_dry);
        -- cold tier (export_target): export the archive tables, then drop the verified ones past export_warm_retention
        CALL _export_step(v_id, v_dry);
      END;
    END LOOP;
    CLOSE cur;

    SET SESSION lock_wait_timeout = v_old_lwt, SESSION group_concat_max_len = v_old_gcml;

    IF p_table IS NULL AND NOT v_dry THEN
      BEGIN
        DECLARE v_perrno INT DEFAULT 0;
        DECLARE v_pmsg TEXT DEFAULT NULL;
        -- a failed purge must not fail the run: log an alert; a failing log insert is ignored too
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
        BEGIN
          DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
          GET DIAGNOSTICS CONDITION 1 v_perrno = MYSQL_ERRNO, v_pmsg = MESSAGE_TEXT;
          CALL _log(NULL, 'maintenance', 'alert', NULL, CONCAT('part_log purge failed: errno ', v_perrno, ': ', v_pmsg));
        END;
        IF _setting('log_retention_days') REGEXP '^[0-9]{1,18}$' THEN
          SET v_days = LEAST(CAST(_setting('log_retention_days') AS UNSIGNED), 36500);
        ELSE
          SET v_days = 0;
          CALL _log(NULL, 'maintenance', 'alert', NULL, 'setting log_retention_days is not a whole number from 0 to 36500; part_log is not purged');
        END IF;
        IF v_days > 0 THEN
          DELETE FROM part_log WHERE logged_at < NOW(3) - INTERVAL v_days DAY ORDER BY logged_at LIMIT 10000;
        END IF;
      END;
    END IF;
    DO RELEASE_LOCK('partman.maintenance');
    SET v_locked = FALSE;
    SET @partman_run_id = NULL;
  END IF;

  IF v_dry THEN
    SELECT action, statement, message
      FROM part_log
     WHERE v_run IS NOT NULL AND run_id = v_run AND status IN ('dry_run', 'error', 'alert', 'skipped')
     ORDER BY id;
  ELSEIF v_run IS NOT NULL AND _setting('raise_on_error') = 'on' THEN
    SET v_nfail = (SELECT COUNT(DISTINCT config_id) FROM part_log WHERE run_id = v_run AND status = 'error');
    IF v_nfail > 0 THEN
      CALL _fail(CONCAT('maintenance run ', v_run, ': ', v_nfail, ' table(s) failed'));
    END IF;
  END IF;
END$$

DELIMITER ;
