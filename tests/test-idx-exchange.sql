-- EXCHANGE PARTITION needs an identical structure and identical indexes (server error 1736). The product's
-- retention with retention_keep_index = 0 still archives (it exchanges first and drops the indexes of the archive after),
-- and an INSTANT column blocks EXCHANGE on MySQL 8 with an alert in part_log.
-- Sources: MySQL manual "Exchanging Partitions and Subpartitions with Tables" (identical definitions, no FK, same indexes).
CALL tap.plan(23);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
SET @is_mariadb = (SELECT VERSION() LIKE '%MariaDB%');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, user_id INT NULL, payload VARCHAR(32),
  PRIMARY KEY (id, created_at), KEY ix_user (user_id));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
INSERT INTO t.events (created_at, user_id, payload) VALUES ('2026-11-10 08:00:00', 1, 'a'), ('2026-11-11 08:00:00', 2, 'b'),
  ('2026-11-12 08:00:00', 3, 'c'), ('2026-11-13 08:00:00', 4, 'd');

-- ---- the server rules ----------------------------------------------------------------------------------
CREATE TABLE t.noidx LIKE t.events;
ALTER TABLE t.noidx REMOVE PARTITIONING;
ALTER TABLE t.noidx DROP INDEX ix_user;
CALL tap._run('ALTER TABLE t.events EXCHANGE PARTITION p20261110 WITH TABLE t.noidx', @e, @m);
CALL tap.is(@e, '1736', 'server: a table with fewer indexes is error 1736 (different definitions)');
CALL tap.matches(@m, 'different definitions', 'server: message');
CALL tap.partition_rows_is('t', 'events', 'p20261110', 1, 'refused exchange moved nothing');

ALTER TABLE t.noidx ADD INDEX ix_other (payload);
CALL tap._run('ALTER TABLE t.events EXCHANGE PARTITION p20261110 WITH TABLE t.noidx', @e, @m);
CALL tap.is(@e, '1736', 'server: a different index (other name and column) is error 1736');
DROP TABLE t.noidx;

CREATE TABLE t.same LIKE t.events;
ALTER TABLE t.same REMOVE PARTITIONING;
CALL tap._run('ALTER TABLE t.events EXCHANGE PARTITION p20261110 WITH TABLE t.same', @e, @m);
CALL tap.is(@e, '0', 'server: identical structure and indexes exchange');
CALL tap.query_is('SELECT COUNT(*) FROM t.same', '1', 'the row moved to the table');
CALL tap.partition_rows_is('t', 'events', 'p20261110', 0, 'and the partition is empty');
-- give it back for the retention case below
CALL tap._run('ALTER TABLE t.events EXCHANGE PARTITION p20261110 WITH TABLE t.same', @e, @m);
CALL tap.partition_rows_is('t', 'events', 'p20261110', 1, 'exchange back');
DROP TABLE t.same;

-- ---- the product, retention_keep_index = 0 --------------------------------------------------------------
-- What happens today: the product exchanges while the archive table still has every index (a clone of the
-- parent), then drops the secondary indexes of the archive. Retention succeeds and the archive keeps the rows.
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 1, retention_keep_index = 0 WHERE table_name = 'events';
CALL tap.set_now('2026-11-13 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance with retention_keep_index = 0');
CALL tap.has_table('t', 'events_p20261110', 'archive table exists');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261110', '1', 'archive holds the rows');
CALL tap.query_is('SELECT GROUP_CONCAT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events_p20261110''', 'PRIMARY', 'archive has only the primary key');
CALL tap.log_count_is('t.events', 'retention', 'error', 0, 'no error logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''ok'' AND statement LIKE ''%EXCHANGE PARTITION%''',
                  '1', 'the exchange ran first, with the archive still carrying the indexes');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events'' AND INDEX_NAME <> ''PRIMARY''', '1', 'the parent keeps ix_user');

-- ---- ADD COLUMN ... ALGORITHM=INSTANT -------------------------------------------------------------------
CALL tap.lives_ok('ALTER TABLE t.events ADD COLUMN extra INT NULL, ALGORITHM=INSTANT', 'ADD COLUMN INSTANT on the parent');
CREATE TABLE t.probe LIKE t.events;
ALTER TABLE t.probe REMOVE PARTITIONING;
CALL tap._run('ALTER TABLE t.events EXCHANGE PARTITION p20261111 WITH TABLE t.probe', @e, @m);
-- MySQL 8.0.29+: error (row versions); MariaDB: INSTANT columns do not block EXCHANGE
CALL tap.query_is('SELECT IF(@is_mariadb, @e = 0, @e <> 0)', '1', 'server: EXCHANGE refused on MySQL after an INSTANT column, allowed on MariaDB');
CALL tap.exec_mariadb('ALTER TABLE t.events EXCHANGE PARTITION p20261111 WITH TABLE t.probe');
DROP TABLE t.probe;
CALL tap.partition_rows_is('t', 'events', 'p20261111', 1, 'p20261111 holds its row again (MariaDB exchanged back)');

-- p20261111 expires at 2026-11-14 12:00 (cut = 11-12 12:00). retention_keep_index is still 0.
CALL tap.set_now('2026-11-14 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance after the INSTANT column');
CALL tap.log_count_is('t.events', 'retention', 'alert', IF(@is_mariadb, 0, 1), 'MySQL: one alert in part_log; MariaDB: none');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''alert''
                    AND message LIKE ''%EXCHANGE%INSTANT%TOTAL_ROW_VERSIONS%rebuild%''', IF(@is_mariadb, '0', '1'),
                  'MySQL: the alert explains cause and cure (rebuild the table)');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events'' AND PARTITION_NAME = ''p20261111''',
                  IF(@is_mariadb, '0', '1'), 'MySQL: the expired partition stays (data safe); MariaDB: archived');
CALL tap.log_count_is('t.events', NULL, 'error', 0, 'no error either way: the failure is an alert, not an error');
CALL tap.finish();
