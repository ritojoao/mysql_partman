-- mysql_partman: create a least-privilege account to own the routines.
--
-- Why: the routines are SQL SECURITY DEFINER, so everything they do runs with the
-- privileges of the account that owns them. Installing as root makes root the owner.
-- With this account the owner can maintain partitions and nothing else of note: no SUPER,
-- no FILE, no GRANT OPTION, no user management. Its grants on *.* (section 2) do include the mysql
-- schema; partman refuses to take a table name in mysql, sys, partman, information_schema or
-- performance_schema.
-- EXECUTE on partman is administrator access: whoever calls a procedure acts with this account's
-- privileges, so it can read, move and drop the data of every table the account reaches.
--
-- Use:
--   1. Edit the three SET lines below (name, host, password), and the schemas variant if wanted.
--   2. mysql -u root -p < bin/create_definer.sql
--   3. ./build.sh --definer 'partman_owner@localhost'
--   4. mysql -u partman_owner -p < dist/mysql_partman--<version>.sql
--      (the owner creates schema partman itself: it holds every privilege on partman.*)
--   5. GRANT EXECUTE ON partman.* TO 'dba'@'localhost';    -- administrator and maintenance accounts only
--      Application accounts get only the views, never EXECUTE:
--      GRANT SELECT ON partman.status TO 'app'@'%';  GRANT SELECT ON partman.partitions TO 'app'@'%';
--
-- The script stops before CREATE USER while the password is empty or still the CHANGE_ME one.
-- Re-running this file is safe: the account is created if missing, the password is NOT
-- changed on a second run, and the grants are re-applied. An owner created by an earlier version of this file has no
-- TRIGGER privilege: run the file again after the upgrade.
--
-- Prerequisites:
--   * log_bin_trust_function_creators = 1 when the binary log is on (the default on MySQL 8).
--     Without it the install fails with error 1419 (an account without SUPER cannot create
--     functions); the installer is the only step that needs it. RDS and Aurora set it already.
--   * Limit: the views partitions and status read information_schema as the caller, and MySQL
--     shows a table's partitions only to accounts holding a privilege on it. A caller without
--     one sees no rows there. Procedures are unaffected (they run as the owner).
--
-- Each grant below was checked by revoking it and running tests/shell/test-least-privilege.sh.
--
-- Tested on MySQL 8.0.39, 8.4 and the current release by tests/shell/test-least-privilege.sh.

-- ---------------------------------------------------------------------------------------
-- Settings: change these.
-- ---------------------------------------------------------------------------------------
SET @partman_owner_user = 'partman_owner';
SET @partman_owner_host = 'localhost';
SET @partman_owner_pass = 'CHANGE_ME_before_running';

-- ---------------------------------------------------------------------------------------
-- The account
-- ---------------------------------------------------------------------------------------
-- Stop here, with the reason in the error text, unless the password was set. SIGNAL cannot be prepared,
-- so the refusal is a SELECT from a table that does not exist. LEFT, not LIKE with a backslash: under sql_mode
-- NO_BACKSLASH_ESCAPES the pattern would not match and the placeholder would be accepted.
SET @partman_sql = IF(COALESCE(@partman_owner_pass, '') = '' OR LEFT(@partman_owner_pass, 9) = 'CHANGE_ME',
                      'SELECT * FROM information_schema.`set @partman_owner_pass before running`', 'DO 0');
PREPARE partman_stmt FROM @partman_sql;
EXECUTE partman_stmt;
DEALLOCATE PREPARE partman_stmt;

SET @partman_sql = CONCAT('CREATE USER IF NOT EXISTS ', QUOTE(@partman_owner_user), '@', QUOTE(@partman_owner_host),
                          ' IDENTIFIED BY ', QUOTE(@partman_owner_pass));
PREPARE partman_stmt FROM @partman_sql;
EXECUTE partman_stmt;
DEALLOCATE PREPARE partman_stmt;

SET @partman_acct = CONCAT(QUOTE(@partman_owner_user), '@', QUOTE(@partman_owner_host));

-- ---------------------------------------------------------------------------------------
-- 1. The partman schema (its own tables, routines, views, event, temporary tables).
--    INSERT, UPDATE, DELETE, SELECT   part_config, part_log, part_settings, part_async_queue, part_throttle
--    (SELECT, INSERT, DELETE, CREATE, ALTER, DROP, INDEX are also covered by section 2 while it
--     grants *.*; they are repeated here so the per-schema variant keeps working.)
--    CREATE, ALTER, DROP, INDEX       install and re-install (CREATE TABLE IF NOT EXISTS,
--                                     DROP PROCEDURE / FUNCTION IF EXISTS, update scripts)
--    CREATE ROUTINE, ALTER ROUTINE    the routines; ALTER ROUTINE is also what DROP ROUTINE
--                                     checks when the installer replaces them
--    EXECUTE                          routines call each other as the definer
--                                     (throttle_set and throttle_clear are operator routines: whoever has EXECUTE on
--                                     partman.* can turn the throttle flag on or off; do not grant EXECUTE to
--                                     application accounts)
--    EVENT                            the hourly run_maintenance_event
--    CREATE VIEW                      views partitions and status (SHOW VIEW was tried and is not needed)
--    CREATE TEMPORARY TABLES          _bounds and _decode_bounds (retention, maintenance) build a temporary table per call
-- ---------------------------------------------------------------------------------------
SET @partman_sql = CONCAT(
  'GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, CREATE ROUTINE, ALTER ROUTINE, EXECUTE, ',
  'EVENT, CREATE VIEW, CREATE TEMPORARY TABLES ON partman.* TO ', @partman_acct);
PREPARE partman_stmt FROM @partman_sql;
EXECUTE partman_stmt;
DEALLOCATE PREPARE partman_stmt;

-- ---------------------------------------------------------------------------------------
-- 2. The managed schemas and the retention schemas: here, every schema (*.*).
--    SELECT              MAX(control), counts in pmax, and information_schema: MySQL shows
--                        a table's partitions to an account only if it has a privilege on it
--    ALTER               REORGANIZE / ADD / DROP PARTITION, REMOVE PARTITIONING, ANALYZE
--                        PARTITION, EXCHANGE PARTITION, dropping secondary indexes of archives
--    CREATE              CREATE TABLE ... LIKE for archive tables (retention_keep_table)
--    DROP                DROP PARTITION; the archive table is also dropped on a failed attempt
--    INSERT              EXCHANGE PARTITION needs INSERT and CREATE on both tables, and
--                        partition_data_proc / undo_partition_proc copy rows
--    DELETE              partition_data_proc with delete_source, undo_partition_proc
--    INDEX               ALTER TABLE ... ADD / DROP INDEX on archive tables
--    TRIGGER             information_schema.TRIGGERS shows a table's triggers only with it; without it
--                        the staged drain does not see them and fires them for every row it moves.
--                        It also lets the account create and drop triggers.
--    *.* covers the mysql, sys and partman schemas too. partman refuses their table names; to keep
--    the account itself out of them, use the per-schema variant below.
-- ---------------------------------------------------------------------------------------
SET @partman_sql = CONCAT('GRANT SELECT, INSERT, DELETE, ALTER, CREATE, DROP, INDEX, TRIGGER ON *.* TO ', @partman_acct);
PREPARE partman_stmt FROM @partman_sql;
EXECUTE partman_stmt;
DEALLOCATE PREPARE partman_stmt;

-- ---------------------------------------------------------------------------------------
-- 3. The long-transaction pre-check (optional: without these grants it is silent and
--    every table is maintained, even when a transaction holds a metadata lock on it).
--    PROCESS                               information_schema.INNODB_TRX lists only the
--                                          account's own transactions without it
--    performance_schema.metadata_locks,
--    performance_schema.threads            who holds a metadata lock on the table
--    (performance_schema can be OFF; the check then does nothing.)
-- ---------------------------------------------------------------------------------------
SET @partman_sql = CONCAT('GRANT PROCESS ON *.* TO ', @partman_acct);
PREPARE partman_stmt FROM @partman_sql;
EXECUTE partman_stmt;
DEALLOCATE PREPARE partman_stmt;

SET @partman_sql = CONCAT('GRANT SELECT ON performance_schema.metadata_locks TO ', @partman_acct);
PREPARE partman_stmt FROM @partman_sql;
EXECUTE partman_stmt;
DEALLOCATE PREPARE partman_stmt;

SET @partman_sql = CONCAT('GRANT SELECT ON performance_schema.threads TO ', @partman_acct);
PREPARE partman_stmt FROM @partman_sql;
EXECUTE partman_stmt;
DEALLOCATE PREPARE partman_stmt;

-- ---------------------------------------------------------------------------------------
-- Variant: grants per schema instead of *.*
--
-- Replace section 2 with one block per managed schema and per retention schema, for
-- example for a schema `app` and an archive schema `app_archive` (the archive schema must
-- exist before create_partition names it as retention_schema, and the account must hold a
-- privilege on it, otherwise MySQL hides it from information_schema and partman answers
-- "schema does not exist"):
--
--   GRANT SELECT, INSERT, DELETE, ALTER, CREATE, DROP, INDEX, TRIGGER ON `app`.*         TO 'partman_owner'@'localhost';
--   GRANT SELECT, INSERT, DELETE, ALTER, CREATE, DROP, INDEX, TRIGGER ON `app_archive`.* TO 'partman_owner'@'localhost';
--
-- Keep the PROCESS grant of section 3 (it is global by nature) and the partman.* grant of
-- section 1. A table in a schema without a grant is simply not reachable: create_partition
-- refuses it with "table not found". Add a block when a new schema comes under management.
-- To narrow it further, the archive schema needs only SELECT, INSERT, CREATE, ALTER, DROP.
-- ---------------------------------------------------------------------------------------

SET @partman_sql = NULL;
SELECT CONCAT('partman: account ', @partman_acct, ' ready; build with ./build.sh --definer ',
              QUOTE(CONCAT(@partman_owner_user, '@', @partman_owner_host))) AS result;
