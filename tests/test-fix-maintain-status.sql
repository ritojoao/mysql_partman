-- status.premade: the table's time_zone decides "now" for wall clock bounds, and rows in pmax leave nothing ahead.
CALL tap.plan(5);
SET time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:30:00');
SET @partman_quiet = 1;

CREATE TABLE t.h (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.h', 'created_at', 'time', '1 hour', 4);
UPDATE partman.part_config SET time_zone = '+00:00' WHERE table_name = 'h';
CALL tap.query_is('SELECT premade FROM partman.status WHERE table_name = ''h''', '4', 'session in the table zone');
SET time_zone = '-03:00';
CALL tap.query_is('SELECT premade FROM partman.status WHERE table_name = ''h''', '4', 'session behind the table zone');
SET time_zone = '+03:00';
CALL tap.query_is('SELECT premade FROM partman.status WHERE table_name = ''h''', '4', 'session ahead of the table zone');
SET time_zone = '+00:00';

CREATE TABLE t.i (id BIGINT NOT NULL PRIMARY KEY);
CALL partman.create_parent('t.i', 'id', 'id', '10', 4);
INSERT INTO t.i VALUES (1000), (1001), (1002);
ANALYZE TABLE t.i;
/*!80003 SET SESSION information_schema_stats_expiry = 0 */;
CALL tap.query_is('SELECT premade FROM partman.status WHERE table_name = ''i''', '0', 'rows in pmax: nothing is ahead');
CALL tap.query_is('SELECT pmax_rows_estimate > 0 FROM partman.status WHERE table_name = ''i''', '1', 'pmax holds them');
CALL tap.finish();
