-- one maintenance run over 60 managed tables (40 time, 20 id): premake, idempotence, retention on 10, one dropped table
-- Layouts (premake 2): time table at NOW() = D: p<D>,p<D+1>,p<D+2>,pmax. Id table (interval 1000): p0,p1000,p2000,pmax.
CALL tap.plan(41);
CALL tap.set_now('2026-11-10 12:00:00');

-- s01..s40 time (daily), s41..s60 id (interval 1000); bump_ids inserts one row with the given id into every id table
DROP PROCEDURE IF EXISTS t.mk_many;
DROP PROCEDURE IF EXISTS t.bump_ids;
DROP VIEW IF EXISTS t.pc;
DELIMITER $$
CREATE PROCEDURE t.mk_many()
BEGIN
  DECLARE i INT DEFAULT 1;
  DECLARE v_name VARCHAR(8);
  WHILE i <= 60 DO
    SET v_name = CONCAT('s', LPAD(i, 2, '0'));
    IF i <= 40 THEN
      SET @mk_sql = CONCAT('CREATE TABLE t.', v_name,
        ' (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))');
    ELSE
      SET @mk_sql = CONCAT('CREATE TABLE t.', v_name, ' (id BIGINT NOT NULL, note VARCHAR(20), PRIMARY KEY (id))');
    END IF;
    PREPARE mk_stmt FROM @mk_sql;
    EXECUTE mk_stmt;
    DEALLOCATE PREPARE mk_stmt;
    IF i <= 40 THEN
      SET @mk_sql = CONCAT('CALL partman.create_parent(''t.', v_name, ''', ''created_at'', ''time'', ''1 day'', 2)');
    ELSE
      SET @mk_sql = CONCAT('CALL partman.create_parent(''t.', v_name, ''', ''id'', ''id'', ''1000'', 2)');
    END IF;
    PREPARE mk_stmt FROM @mk_sql;
    EXECUTE mk_stmt;
    DEALLOCATE PREPARE mk_stmt;
    SET i = i + 1;
  END WHILE;
END$$

CREATE PROCEDURE t.bump_ids(IN p_id BIGINT)
BEGIN
  DECLARE i INT DEFAULT 41;
  WHILE i <= 60 DO
    SET @mk_sql = CONCAT('INSERT INTO t.s', LPAD(i, 2, '0'), ' (id) VALUES (', p_id, ')');
    PREPARE mk_stmt FROM @mk_sql;
    EXECUTE mk_stmt;
    DEALLOCATE PREPARE mk_stmt;
    SET i = i + 1;
  END WHILE;
END$$
DELIMITER ;

-- partitions per table in schema t (pmax included) and the name of the first one
CREATE VIEW t.pc AS
SELECT TABLE_NAME AS tbl, COUNT(*) AS n, MAX(CASE WHEN PARTITION_ORDINAL_POSITION = 1 THEN PARTITION_NAME END) AS first_part
  FROM information_schema.PARTITIONS
 WHERE TABLE_SCHEMA = 't' AND PARTITION_NAME IS NOT NULL
   AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1)
 GROUP BY TABLE_NAME;

-- 1. creation
CALL tap.lives_ok('CALL t.mk_many()', 'sixty tables created and managed');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_schema = ''t''', '60', '60 rows in part_config');
CALL tap.query_is('SELECT CONCAT_WS('','', SUM(partition_type = ''time''), SUM(partition_type = ''id''))
                     FROM partman.part_config WHERE table_schema = ''t''', '40,20', '40 time and 20 id tables');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s01'' AND ''s40'' AND COALESCE(v.n, 0) <> 4',
                  '0', 'time tables off the expected 4 partitions: none');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s41'' AND ''s60'' AND COALESCE(v.n, 0) <> 4',
                  '0', 'id tables off the expected 4 partitions: none');

-- 2. five days later: time tables add p+3..p+7 (target = day + 3), id tables at max(id) 2500 add p3000 and p4000
CALL t.bump_ids(2500);
CALL tap.set_now('2026-11-15 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'one run over all tables');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s01'' AND ''s40'' AND COALESCE(v.n, 0) <> 9',
                  '0', 'time tables off the expected 9 partitions: none (5 more)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s41'' AND ''s60'' AND COALESCE(v.n, 0) <> 6',
                  '0', 'id tables off the expected 6 partitions: none (p3000 and p4000)');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'no error row');
CALL tap.log_count_is(NULL, NULL, 'alert', 0, 'no alert row');
CALL tap.query_is('SELECT COUNT(DISTINCT run_id) FROM partman.part_log
                    WHERE id > (SELECT log_base FROM tap.state WHERE id = 1) AND run_id IS NOT NULL',
                  '1', 'a single run_id in the log');
CALL tap.query_is('SELECT COUNT(DISTINCT config_id) FROM partman.part_log
                    WHERE id > (SELECT log_base FROM tap.state WHERE id = 1) AND run_id IS NOT NULL
                      AND action = ''premake'' AND status = ''ok''',
                  '60', 'that run id covers 60 tables with a premake ok row');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_schema = ''t''', '60', 'status view: 60 rows');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status
                    WHERE table_schema = ''t''
                      AND (last_status IS NULL OR last_status <> ''ok'' OR errors_24h > 0 OR alerts_24h > 0
                           OR maintenance_last_run IS NULL)',
                  '0', 'status view: no table flagged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status
                    WHERE table_schema = ''t'' AND table_name BETWEEN ''s01'' AND ''s40'' AND premade <> premake',
                  '0', 'status view: every time table has premake partitions ahead of now');

-- 3. second run at once: nothing to do
SET @b = (SELECT COALESCE(MAX(id), 0) FROM partman.part_log);
CALL tap.lives_ok('CALL partman.run_maintenance()', 'second run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s01'' AND ''s40'' AND COALESCE(v.n, 0) <> 9',
                  '0', 'time tables unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s41'' AND ''s60'' AND COALESCE(v.n, 0) <> 6',
                  '0', 'id tables unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE id > @b AND action = ''premake''', '0',
                  'no new premake row');

-- 4. retention 5 day on s01..s10, thirty days later (now 12-15 12:00, cut 12-10 12:00): p20261110..p20261209 expire,
-- p20261210 (bound 12-11 00:00) stays; every time table also grows to p20261217 (target 12-18), 39 partitions
UPDATE partman.part_config SET retention = '5 day', retention_keep_table = 0
 WHERE table_schema = 't' AND table_name BETWEEN 's01' AND 's10';
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_schema = ''t'' AND retention IS NOT NULL',
                  '10', 'retention set on 10 tables');
CALL tap.set_now('2026-12-15 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run thirty days later');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s01'' AND ''s10'' AND COALESCE(v.n, 0) <> 9',
                  '0', 'the 10 tables with retention: none off the expected 9 partitions (p20261210..p20261217, pmax)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s11'' AND ''s40'' AND COALESCE(v.n, 0) <> 39',
                  '0', 'the other 30 time tables: none off 39 partitions, nothing lost');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s41'' AND ''s60'' AND COALESCE(v.n, 0) <> 6',
                  '0', 'id tables without retention: unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s01'' AND ''s10''
                      AND COALESCE(v.first_part, '''') <> ''p20261210''',
                  '0', 'retention tables start at p20261210');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s11'' AND ''s40''
                      AND COALESCE(v.first_part, '''') <> ''p20261110''',
                  '0', 'tables without retention still start at p20261110');
CALL tap.log_count_is(NULL, 'retention', 'ok', 10, 'one DROP PARTITION statement per retention table');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'still no error row');

-- 5. one table dropped behind partman's back; one day later (12-16 12:00, cut 12-11 12:00): time tables add p20261218,
-- id tables at max(id) 3500 add p5000, retention tables also lose p20261210
SET @b2 = (SELECT COALESCE(MAX(id), 0) FROM partman.part_log);
DROP TABLE t.s20;
CALL t.bump_ids(3500);
CALL tap.set_now('2026-12-16 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run with a missing table does not fail');
CALL tap.log_count_is('t.s20', 'maintenance', 'error', 1, 'missing table: one error row');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log
                    WHERE table_schema = ''t'' AND table_name = ''s20'' AND action = ''maintenance'' AND status = ''error''
                      AND message LIKE ''%unexpected layout%''',
                  '1', 'missing table: the message says unexpected layout');
CALL tap.log_count_is(NULL, NULL, 'error', 1, 'only that table failed');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''s20''
                      AND maintenance_last_run IS NULL', '1', 'config row kept, maintenance_last_run cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s01'' AND ''s10'' AND COALESCE(v.n, 0) <> 9',
                  '0', 'retention tables: one added, one dropped, still 9');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s11'' AND ''s40'' AND c.table_name <> ''s20''
                      AND COALESCE(v.n, 0) <> 40',
                  '0', 'the other 29 time tables got p20261218');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s41'' AND ''s60'' AND COALESCE(v.n, 0) <> 7',
                  '0', 'id tables got p5000');
CALL tap.query_is('SELECT COUNT(DISTINCT config_id) FROM partman.part_log
                    WHERE id > @b2 AND action = ''premake'' AND status = ''ok''',
                  '59', '59 tables got a premake ok row in that run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config c LEFT JOIN t.pc v ON v.tbl = c.table_name
                    WHERE c.table_schema = ''t'' AND c.table_name BETWEEN ''s01'' AND ''s10''
                      AND COALESCE(v.first_part, '''') <> ''p20261211''',
                  '0', 'retention tables start at p20261211');
CALL tap.query_is('SELECT last_status FROM partman.status WHERE table_schema = ''t'' AND table_name = ''s20''',
                  'error', 'status view: s20 is in error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status
                    WHERE table_schema = ''t'' AND table_name <> ''s20'' AND (last_status IS NULL OR last_status <> ''ok'')',
                  '0', 'status view: the other 59 are ok');

DROP PROCEDURE t.mk_many;
DROP PROCEDURE t.bump_ids;
DROP VIEW t.pc;
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = ''t''', '0', 'helper procedures dropped');

CALL tap.finish();
