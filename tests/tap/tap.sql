-- TAP library for mysql_partman tests. Schema `tap`, never installed in production.
-- Install: mysql -u root < tests/tap/tap.sql      (see docs/testing.md)
-- Output is TAP 12, one line per SELECT row. Run clients with
--   mysql --batch --raw --skip-column-names

DROP DATABASE IF EXISTS tap;
CREATE DATABASE tap;
USE tap;

CREATE TABLE state (
  id         TINYINT NOT NULL PRIMARY KEY,
  plan       INT NULL,
  count      INT NOT NULL DEFAULT 0,
  failed     INT NOT NULL DEFAULT 0,
  started_at DATETIME NULL,
  log_base   BIGINT NOT NULL DEFAULT 0
) ENGINE = InnoDB;
INSERT INTO state (id) VALUES (1);

DELIMITER $$

-- Internal: record and print one assertion. While @tap_skip_n > 0 (see skip_mariadb) the assertion is
-- reported as a passing "# SKIP" result whatever its outcome, so the plan has the same count on every server.
CREATE PROCEDURE _emit(IN p_ok INT, IN p_desc TEXT, IN p_have TEXT, IN p_want TEXT, IN p_diag INT)
BEGIN
  DECLARE v_n INT;
  DECLARE v_ok INT DEFAULT COALESCE(p_ok, 0) <> 0;
  DECLARE v_desc TEXT DEFAULT p_desc;
  IF COALESCE(@tap_skip_n, 0) > 0 THEN
    SET @tap_skip_n = @tap_skip_n - 1;
    SET v_ok = 1, v_desc = CONCAT(COALESCE(p_desc, ''), ' # SKIP ', COALESCE(@tap_skip_reason, ''));
  END IF;
  UPDATE tap.state SET count = count + 1, failed = failed + IF(v_ok, 0, 1) WHERE id = 1;
  SELECT count INTO v_n FROM tap.state WHERE id = 1;
  SELECT CONCAT(IF(v_ok, 'ok ', 'not ok '), v_n, IF(v_desc IS NULL OR v_desc = '', '', CONCAT(' - ', v_desc)));
  IF NOT v_ok AND p_diag THEN
    SELECT CONCAT('# have: ', COALESCE(REPLACE(p_have, '\n', ' '), 'NULL'));
    SELECT CONCAT('# want: ', COALESCE(REPLACE(p_want, '\n', ' '), 'NULL'));
  END IF;
END$$

-- Internal: 1 on MariaDB, 0 on MySQL (the tap schema does not depend on partman).
CREATE FUNCTION is_mariadb() RETURNS INT DETERMINISTIC NO SQL
BEGIN
  RETURN VERSION() LIKE '%MariaDB%';
END$$

-- Internal: run a statement that only exists on MySQL; nothing on MariaDB. Dynamic SQL, so MariaDB never parses it.
CREATE PROCEDURE _exec(IN p_sql TEXT)
BEGIN
  SET @tap_exec = p_sql;
  PREPARE tap_exec_stmt FROM @tap_exec;
  EXECUTE tap_exec_stmt;
  DEALLOCATE PREPARE tap_exec_stmt;
END$$

-- Internal: run SQL text, return errno (0 = success) and message.
CREATE PROCEDURE _run(IN p_sql TEXT, OUT p_errno INT, OUT p_msg TEXT)
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
    GET DIAGNOSTICS CONDITION 1 p_errno = MYSQL_ERRNO, p_msg = MESSAGE_TEXT;
  SET p_errno = 0, p_msg = NULL;
  SET @tap_sql = p_sql;
  PREPARE tap_stmt FROM @tap_sql;
  EXECUTE tap_stmt;
  DEALLOCATE PREPARE tap_stmt;
END$$

-- Internal: run a one-value SELECT into @tap_v and return it. The CAST keeps the user
-- variable a string: a variable first used as a number would be read back as a number.
CREATE PROCEDURE _value(IN p_select TEXT, OUT p_have TEXT, OUT p_errno INT, OUT p_msg TEXT)
BEGIN
  SET @tap_v = '';
  CALL tap._run(CONCAT('SELECT CAST((', p_select, ') AS CHAR) INTO @tap_v'), p_errno, p_msg);
  SET p_have = @tap_v;
END$$

-- Portability helpers. A test file must run on MySQL and MariaDB with the same plan.
-- skip(desc, reason): one passing "ok N - desc # SKIP reason" result, on every server.
CREATE PROCEDURE skip(IN p_desc TEXT, IN p_reason TEXT)
BEGIN
  CALL tap._emit(1, CONCAT(COALESCE(p_desc, ''), ' # SKIP ', COALESCE(p_reason, '')), NULL, NULL, 0);
END$$

-- skip_mariadb(n, reason): on MariaDB the next n assertions run as usual but are reported as passing
-- "# SKIP mariadb: reason" results; on MySQL it does nothing, so the asserts stay strict there.
CREATE PROCEDURE skip_mariadb(IN p_n INT, IN p_reason TEXT)
BEGIN
  IF tap.is_mariadb() THEN
    SET @tap_skip_n = p_n, @tap_skip_reason = CONCAT('mariadb: ', COALESCE(p_reason, ''));
  END IF;
END$$

-- mysql_only_set(assignment): SET SESSION <assignment> on MySQL, nothing on MariaDB, for variables MariaDB
-- does not have (for example information_schema_stats_expiry = 0).
CREATE PROCEDURE mysql_only_set(IN p_assignment TEXT)
BEGIN
  IF NOT tap.is_mariadb() THEN
    CALL tap._exec(CONCAT('SET SESSION ', p_assignment));
  END IF;
END$$

-- set_recursion_depth(n): the recursive CTE limit, cte_max_recursion_depth on MySQL and
-- max_recursive_iterations on MariaDB.
CREATE PROCEDURE set_recursion_depth(IN p_n BIGINT)
BEGIN
  CALL tap._exec(CONCAT('SET SESSION ', IF(tap.is_mariadb(), 'max_recursive_iterations', 'cte_max_recursion_depth'),
                        ' = ', p_n));
END$$

-- exec_mysql(sql) and exec_mariadb(sql): run a statement on one server flavor only (dynamic SQL, never parsed
-- by the other one). A failing statement is an error in the test output.
CREATE PROCEDURE exec_mysql(IN p_sql TEXT)
BEGIN
  IF NOT tap.is_mariadb() THEN CALL tap._exec(p_sql); END IF;
END$$

CREATE PROCEDURE exec_mariadb(IN p_sql TEXT)
BEGIN
  IF tap.is_mariadb() THEN CALL tap._exec(p_sql); END IF;
END$$

CREATE PROCEDURE plan(IN p_n INT)
BEGIN
  DECLARE v_base BIGINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET v_base = 0;
  SET @tap_skip_n = 0, @tap_skip_reason = NULL;
  SELECT COALESCE(MAX(id), 0) INTO v_base FROM partman.part_log;
  REPLACE INTO tap.state (id, plan, count, failed, started_at, log_base)
    VALUES (1, p_n, 0, 0, NOW(), v_base);
END$$

CREATE PROCEDURE diag(IN p_msg TEXT)
BEGIN
  SELECT CONCAT('# ', REPLACE(COALESCE(p_msg, 'NULL'), '\n', ' '));
END$$

CREATE PROCEDURE ok(IN p_cond INT, IN p_desc TEXT)
BEGIN
  CALL tap._emit(p_cond, p_desc, NULL, NULL, 0);
END$$

CREATE PROCEDURE `is`(IN p_have TEXT, IN p_want TEXT, IN p_desc TEXT)
BEGIN
  CALL tap._emit(BINARY p_have <=> BINARY p_want, p_desc, p_have, p_want, 1);
END$$

CREATE PROCEDURE isnt(IN p_have TEXT, IN p_want TEXT, IN p_desc TEXT)
BEGIN
  CALL tap._emit(NOT (BINARY p_have <=> BINARY p_want), p_desc, p_have,
                 CONCAT('anything but ', COALESCE(p_want, 'NULL')), 1);
END$$

CREATE PROCEDURE matches(IN p_have TEXT, IN p_regexp TEXT, IN p_desc TEXT)
BEGIN
  CALL tap._emit(p_have REGEXP p_regexp, p_desc, p_have, CONCAT('match ', p_regexp), 1);
END$$

CREATE PROCEDURE query_is(IN p_sql TEXT, IN p_want TEXT, IN p_desc TEXT)
BEGIN
  DECLARE v_have TEXT;
  DECLARE v_errno INT;
  DECLARE v_msg TEXT;
  CALL tap._value(p_sql, v_have, v_errno, v_msg);
  IF v_errno <> 0 THEN
    CALL tap._emit(0, p_desc, CONCAT('error ', v_errno, ': ', v_msg), p_want, 1);
  ELSE
    CALL tap._emit(BINARY v_have <=> BINARY p_want, p_desc, v_have, p_want, 1);
  END IF;
END$$

CREATE PROCEDURE is_empty(IN p_sql TEXT, IN p_desc TEXT)
BEGIN
  DECLARE v_have TEXT;
  DECLARE v_errno INT;
  DECLARE v_msg TEXT;
  CALL tap._value(CONCAT('SELECT COUNT(*) FROM (', p_sql, ') AS tap_q'), v_have, v_errno, v_msg);
  IF v_errno <> 0 THEN
    CALL tap._emit(0, p_desc, CONCAT('error ', v_errno, ': ', v_msg), '0 rows', 1);
  ELSE
    CALL tap._emit(v_have = '0', p_desc, CONCAT(v_have, ' rows'), '0 rows', 1);
  END IF;
END$$

CREATE PROCEDURE lives_ok(IN p_sql TEXT, IN p_desc TEXT)
BEGIN
  DECLARE v_errno INT;
  DECLARE v_msg TEXT;
  CALL tap._run(p_sql, v_errno, v_msg);
  CALL tap._emit(v_errno = 0, p_desc, CONCAT('error ', v_errno, ': ', v_msg), 'no error', 1);
END$$

CREATE PROCEDURE throws_ok(IN p_sql TEXT, IN p_pattern TEXT, IN p_desc TEXT)
BEGIN
  DECLARE v_errno INT;
  DECLARE v_msg TEXT;
  CALL tap._run(p_sql, v_errno, v_msg);
  IF v_errno = 0 THEN
    CALL tap._emit(0, p_desc, 'no error', CONCAT('error matching ', p_pattern), 1);
  ELSE
    CALL tap._emit(v_msg REGEXP p_pattern, p_desc, CONCAT('error ', v_errno, ': ', v_msg),
                   CONCAT('error matching ', p_pattern), 1);
  END IF;
END$$

CREATE PROCEDURE has_partition(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), IN p_part VARCHAR(64), IN p_desc TEXT)
BEGIN
  DECLARE v_n INT;
  SELECT COUNT(*) INTO v_n FROM information_schema.PARTITIONS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table AND PARTITION_NAME = p_part AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1);
  CALL tap._emit(v_n = 1, p_desc, CONCAT(p_schema, '.', p_table, ' has no partition ', p_part), p_part, 1);
END$$

CREATE PROCEDURE hasnt_partition(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), IN p_part VARCHAR(64), IN p_desc TEXT)
BEGIN
  DECLARE v_n INT;
  SELECT COUNT(*) INTO v_n FROM information_schema.PARTITIONS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table AND PARTITION_NAME = p_part AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1);
  CALL tap._emit(v_n = 0, p_desc, CONCAT(p_schema, '.', p_table, ' has partition ', p_part),
                 CONCAT('no partition ', p_part), 1);
END$$

CREATE PROCEDURE partitions_are(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), IN p_csv TEXT, IN p_desc TEXT)
BEGIN
  DECLARE v_have TEXT;
  SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR ',') INTO v_have
    FROM information_schema.PARTITIONS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table AND PARTITION_NAME IS NOT NULL
     AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1);
  CALL tap._emit(BINARY v_have <=> BINARY p_csv, p_desc, v_have, p_csv, 1);
END$$

CREATE PROCEDURE partition_bound_is(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), IN p_part VARCHAR(64),
                                    IN p_bound TEXT, IN p_desc TEXT)
BEGIN
  DECLARE v_have TEXT;
  SELECT PARTITION_DESCRIPTION INTO v_have FROM information_schema.PARTITIONS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table AND PARTITION_NAME = p_part
     AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1);
  CALL tap._emit(BINARY v_have <=> BINARY p_bound, p_desc, v_have, p_bound, 1);
END$$

CREATE PROCEDURE partition_count_is(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), IN p_n INT, IN p_desc TEXT)
BEGIN
  DECLARE v_n INT;
  SELECT COUNT(*) INTO v_n FROM information_schema.PARTITIONS
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table AND PARTITION_NAME IS NOT NULL
     AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1);
  CALL tap._emit(v_n = p_n, p_desc, v_n, p_n, 1);
END$$

CREATE PROCEDURE partition_rows_is(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), IN p_part VARCHAR(64),
                                   IN p_n BIGINT, IN p_desc TEXT)
BEGIN
  DECLARE v_have TEXT;
  DECLARE v_errno INT;
  DECLARE v_msg TEXT;
  CALL tap._value(CONCAT('SELECT COUNT(*) FROM `', p_schema, '`.`', p_table, '` PARTITION (`', p_part, '`)'),
                  v_have, v_errno, v_msg);
  IF v_errno <> 0 THEN
    CALL tap._emit(0, p_desc, CONCAT('error ', v_errno, ': ', v_msg), p_n, 1);
  ELSE
    CALL tap._emit(v_have = p_n, p_desc, v_have, p_n, 1);
  END IF;
END$$

CREATE PROCEDURE has_table(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), IN p_desc TEXT)
BEGIN
  DECLARE v_n INT;
  SELECT COUNT(*) INTO v_n FROM information_schema.TABLES WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table;
  CALL tap._emit(v_n = 1, p_desc, CONCAT(p_schema, '.', p_table, ' does not exist'), 'table exists', 1);
END$$

CREATE PROCEDURE hasnt_table(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), IN p_desc TEXT)
BEGIN
  DECLARE v_n INT;
  SELECT COUNT(*) INTO v_n FROM information_schema.TABLES WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table;
  CALL tap._emit(v_n = 0, p_desc, CONCAT(p_schema, '.', p_table, ' exists'), 'no such table', 1);
END$$

-- p_table is 'schema.table' or NULL (any); p_action and p_status NULL mean any.
CREATE PROCEDURE log_count_is(IN p_table VARCHAR(129), IN p_action VARCHAR(32), IN p_status VARCHAR(16),
                              IN p_n INT, IN p_desc TEXT)
BEGIN
  DECLARE v_n INT;
  DECLARE v_base BIGINT;
  SELECT log_base INTO v_base FROM tap.state WHERE id = 1;
  SELECT COUNT(*) INTO v_n FROM partman.part_log
   WHERE id > v_base
     AND (p_table IS NULL OR (table_schema = SUBSTRING_INDEX(p_table, '.', 1)
                          AND table_name = SUBSTRING(p_table, LOCATE('.', p_table) + 1)))
     AND (p_action IS NULL OR action = p_action)
     AND (p_status IS NULL OR status = p_status);
  CALL tap._emit(v_n = p_n, p_desc, v_n, p_n, 1);
END$$

-- NOW() follows the session clock afterwards. Time zone: the session's.
CREATE PROCEDURE set_now(IN p_dt DATETIME)
BEGIN
  SET timestamp = UNIX_TIMESTAMP(p_dt);
END$$

CREATE PROCEDURE finish()
BEGIN
  DECLARE v_plan INT;
  DECLARE v_count INT;
  DECLARE v_failed INT;
  SELECT plan, count, failed INTO v_plan, v_count, v_failed FROM tap.state WHERE id = 1;
  SELECT CONCAT('1..', v_count);
  IF v_plan IS NULL OR v_plan <> v_count THEN
    SELECT CONCAT('# Looks like you planned ', COALESCE(v_plan, 'no'), ' tests but ran ', v_count);
  END IF;
  IF v_failed > 0 THEN
    SELECT CONCAT('# Looks like you failed ', v_failed, ' test', IF(v_failed = 1, '', 's'), ' of ', v_count);
  END IF;
END$$

DELIMITER ;
