-- EXCHANGE PARTITION is refused on a table with INSTANT columns: alert and skip retention, premake goes on
CALL tap.plan(13);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
INSERT INTO t.events (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-11 08:00:00'), ('2026-11-12 08:00:00');
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 1 WHERE table_name = 'events';

CALL tap.skip_mariadb(1, 'MySQL 8.0.29+ row versions: MariaDB has no INNODB_TABLES.TOTAL_ROW_VERSIONS and its INSTANT columns do not block EXCHANGE');
CALL tap.query_is('SELECT COALESCE(MAX(TOTAL_ROW_VERSIONS), 0) FROM information_schema.INNODB_TABLES
                    WHERE NAME LIKE ''t/events%''', '0', 'no instant column yet');
CALL tap.lives_ok('ALTER TABLE t.events ADD COLUMN extra INT NULL, ALGORITHM=INSTANT', 'add an INSTANT column');
CALL tap.skip_mariadb(1, 'MySQL 8.0.29+ row versions: MariaDB has no INNODB_TABLES.TOTAL_ROW_VERSIONS and its INSTANT columns do not block EXCHANGE');
CALL tap.query_is('SELECT COALESCE(MAX(TOTAL_ROW_VERSIONS), 0) > 0 FROM information_schema.INNODB_TABLES
                    WHERE NAME LIKE ''t/events%''', '1', 'the table now has row versions');

-- the premise: MySQL itself refuses the EXCHANGE
CREATE TABLE t.probe LIKE t.events;
ALTER TABLE t.probe REMOVE PARTITIONING;
CALL tap.skip_mariadb(1, 'MySQL 8.0.29+ row versions: MariaDB has no INNODB_TABLES.TOTAL_ROW_VERSIONS and its INSTANT columns do not block EXCHANGE');
CALL tap.throws_ok('ALTER TABLE t.events EXCHANGE PARTITION p20261110 WITH TABLE t.probe', '.', 'EXCHANGE is refused');
DROP TABLE t.probe;

-- cut = 2026-11-11 12:00: p20261110 expired
CALL tap.set_now('2026-11-13 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance');
CALL tap.skip_mariadb(2, 'MySQL 8.0.29+ row versions: MariaDB has no INNODB_TABLES.TOTAL_ROW_VERSIONS and its INSTANT columns do not block EXCHANGE');
CALL tap.log_count_is('t.events', 'retention', 'alert', 1, 'alert logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''alert''
                    AND message LIKE ''%EXCHANGE%INSTANT%TOTAL_ROW_VERSIONS%rebuild%''', '1', 'alert explains the cause and the cure');
CALL tap.skip_mariadb(3, 'MySQL 8.0.29+ row versions: MariaDB has no INNODB_TABLES.TOTAL_ROW_VERSIONS and its INSTANT columns do not block EXCHANGE');
CALL tap.has_partition('t', 'events', 'p20261110', 'expired partition is still there');
CALL tap.partition_rows_is('t', 'events', 'p20261110', 1, 'with its row');
CALL tap.hasnt_table('t', 'events_p20261110', 'no archive table');
CALL tap.log_count_is('t.events', NULL, 'error', 0, 'no error');
CALL tap.has_partition('t', 'events', 'p20261116', 'premake still happened');

-- keep_table = 0 only drops, which works with INSTANT columns
UPDATE partman.part_config SET retention_keep_table = 0 WHERE table_name = 'events';
CALL partman.run_maintenance();
CALL tap.hasnt_partition('t', 'events', 'p20261110', 'DROP retention still works');

CALL tap.finish();
