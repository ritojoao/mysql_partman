-- retention_keep_table = 1, failure paths: an archive table that cannot take the partition, an unknown
-- retention_schema, a failure in the middle of several expired partitions (the later ones are still archived)
-- and the run that finishes it, the indexes of archives with retention_keep_index = 0, and a dry run in a
-- setup that fails for real
CALL tap.plan(59);
CALL tap.set_now('2026-11-10 12:00:00');

-- five identical daily tables: ea (case a), eb (b), ec (c), ed (d), ee (e)
CREATE TABLE t.ea (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.eb (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.ec (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.ed (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, payload VARCHAR(32),
  PRIMARY KEY (id, created_at), KEY ix_payload (payload), KEY ix_created_payload (created_at, payload));
CREATE TABLE t.ee (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.ea', 'created_at', 'time', '1 day', 5);
CALL partman.create_parent('t.eb', 'created_at', 'time', '1 day', 5);
CALL partman.create_parent('t.ec', 'created_at', 'time', '1 day', 5);
CALL partman.create_parent('t.ed', 'created_at', 'time', '1 day', 5);
CALL partman.create_parent('t.ee', 'created_at', 'time', '1 day', 5);
INSERT INTO t.ea (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-10 09:00:00'), ('2026-11-11 08:00:00'),
  ('2026-11-12 08:00:00'), ('2026-11-13 08:00:00'), ('2026-11-14 08:00:00');
INSERT INTO t.eb (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-10 09:00:00'), ('2026-11-11 08:00:00'),
  ('2026-11-12 08:00:00'), ('2026-11-13 08:00:00'), ('2026-11-14 08:00:00');
INSERT INTO t.ec (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-10 09:00:00'), ('2026-11-11 08:00:00'),
  ('2026-11-12 08:00:00'), ('2026-11-13 08:00:00'), ('2026-11-14 08:00:00');
INSERT INTO t.ed (created_at, payload) VALUES ('2026-11-10 08:00:00', 'a'), ('2026-11-10 09:00:00', 'b'),
  ('2026-11-11 08:00:00', 'c'), ('2026-11-12 08:00:00', 'd'), ('2026-11-13 08:00:00', 'e'), ('2026-11-14 08:00:00', 'f');
INSERT INTO t.ee (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-10 09:00:00'), ('2026-11-11 08:00:00'),
  ('2026-11-12 08:00:00'), ('2026-11-13 08:00:00'), ('2026-11-14 08:00:00');
UPDATE partman.part_config SET retention = '1 day', retention_keep_table = 1, maintenance_last_run = '2026-11-01 00:00:00'
 WHERE table_schema = 't' AND table_name IN ('ea', 'ec', 'ee');
UPDATE partman.part_config SET retention = '1 day', retention_keep_table = 1, retention_schema = 'no_such_schema',
       maintenance_last_run = '2026-11-01 00:00:00'
 WHERE table_schema = 't' AND table_name = 'eb';
UPDATE partman.part_config SET retention = '1 day', retention_keep_table = 1, retention_keep_index = 0
 WHERE table_schema = 't' AND table_name = 'ed';

-- case a: a table with the archive name and another structure. At 2026-11-13 12:00 the cut is 2026-11-12 12:00:
-- p20261110 and p20261111 are expired. The first one fails at EXCHANGE; the loop goes on and archives the second.
CREATE TABLE t.ea_p20261110 (x INT);
CALL tap.set_now('2026-11-13 12:00:00');
CALL partman.run_maintenance_table('t.ea', NULL, FALSE);
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ea'' AND PARTITION_NAME <= ''p20261112''',
                  'p20261110,p20261112', 'a: only the failing partition stays among the expired ones');
CALL tap.log_count_is('t.ea', 'retention', 'error', 1, 'a: one retention error');
CALL tap.log_count_is('t.ea', 'retention', 'ok', 4, 'a: create, remove partitioning, exchange and drop of the second');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ea'' AND action = ''retention'' AND status = ''error''
                    AND statement LIKE ''ALTER TABLE `t`.`ea` EXCHANGE PARTITION `p20261110` WITH TABLE `t`.`ea_p20261110`''
                    AND message LIKE ''attempt 1, errno %''',
                  '1', 'a: the error is the EXCHANGE of the first partition, with the attempt and errno prefix');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^ea_p''',
                  '2', 'a: the other table and the archive of the second partition');
CALL tap.query_is('SELECT COUNT(*) FROM t.ea_p20261111', '1', 'a: the second partition was archived with its row');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME) FROM information_schema.COLUMNS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ea_p20261110''', 'x', 'a: the other table is untouched');
CALL tap.query_is('SELECT COUNT(*) FROM t.ea', '5', 'a: only the row of the second partition left the table');
CALL tap.partition_rows_is('t', 'ea', 'p20261110', 2, 'a: the partition still holds its rows');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''ea''', '1',
                  'a: maintenance_last_run is NULL after the failure');
CALL tap.log_count_is('t.ea', NULL, 'error', 1, 'a: nothing else failed');

-- case b: retention_schema names a database that does not exist
CALL partman.run_maintenance_table('t.eb', NULL, FALSE);
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''eb'' AND PARTITION_NAME <= ''p20261112''',
                  'p20261110,p20261111,p20261112', 'b: no expired partition was removed');
CALL tap.log_count_is('t.eb', 'retention', 'error', 2, 'b: one retention error for each expired partition');
CALL tap.log_count_is('t.eb', 'retention', 'ok', 0, 'b: no retention statement succeeded');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''eb'' AND action = ''retention'' AND status = ''error''
                    AND statement LIKE ''CREATE TABLE `no_such_schema`.`eb_p20261110` LIKE `t`.`eb`''
                    AND message LIKE ''attempt 1, errno %''',
                  '1', 'b: the error is the CREATE TABLE in the unknown schema, with the attempt and errno prefix');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''eb'' AND action = ''retention'' AND status = ''error''
                    AND statement LIKE ''CREATE TABLE `no_such_schema`.`eb_p20261111` LIKE `t`.`eb`''',
                  '1', 'b: and the second partition was tried too');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_NAME REGEXP ''^eb_p''', '0',
                  'b: no archive table in any schema');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = ''no_such_schema''', '0',
                  'b: the schema was not created');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''eb''', '1',
                  'b: maintenance_last_run is NULL after the failure');
CALL tap.query_is('SELECT COUNT(*) FROM t.eb', '6', 'b: no row left the table');

-- case c: three expired partitions (at 2026-11-14 12:00 the cut is 2026-11-13 12:00: p20261110 to p20261112).
-- The second one has an obstacle: the first and the third are archived, the second stays.
CREATE TABLE t.ec_p20261111 (x INT);
CALL tap.set_now('2026-11-14 12:00:00');
CALL partman.run_maintenance_table('t.ec', NULL, FALSE);
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ec'' AND PARTITION_NAME <= ''p20261112''',
                  'p20261111', 'c: the first and the third partition are gone, the failing one stays');
CALL tap.has_table('t', 'ec_p20261110', 'c: the first archive table exists');
CALL tap.query_is('SELECT COUNT(*) FROM t.ec_p20261110', '2', 'c: and holds the rows of its partition');
CALL tap.has_table('t', 'ec_p20261112', 'c: the third partition was archived after the failure');
CALL tap.query_is('SELECT COUNT(*) FROM t.ec_p20261112', '1', 'c: with its row');
CALL tap.log_count_is('t.ec', 'retention', 'ok', 8, 'c: four statements for each of the first and the third');
CALL tap.log_count_is('t.ec', 'retention', 'error', 1, 'c: one retention error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ec'' AND action = ''retention'' AND status = ''error''
                    AND statement LIKE ''ALTER TABLE `t`.`ec` EXCHANGE PARTITION `p20261111` WITH TABLE `t`.`ec_p20261111`''
                    AND message LIKE ''attempt 1, errno %''',
                  '1', 'c: the error is the EXCHANGE of the second partition');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''ec''', '1',
                  'c: maintenance_last_run is NULL after the failure');
CALL tap.query_is('SELECT COUNT(*) FROM t.ec', '3', 'c: the parent holds the rows of the three remaining days');

-- the obstacle goes away: the next run archives what is left
DROP TABLE t.ec_p20261111;
CALL partman.run_maintenance_table('t.ec', NULL, FALSE);
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ec'' AND PARTITION_NAME <= ''p20261112''',
                  '0', 'c: second run: no expired partition left');
CALL tap.query_is('SELECT GROUP_CONCAT(TABLE_NAME ORDER BY TABLE_NAME) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^ec_p''',
                  'ec_p20261110,ec_p20261111,ec_p20261112', 'c: three archive tables');
CALL tap.query_is('SELECT CONCAT_WS('','', (SELECT COUNT(*) FROM t.ec_p20261110), (SELECT COUNT(*) FROM t.ec_p20261111),
                                    (SELECT COUNT(*) FROM t.ec_p20261112))', '2,1,1', 'c: archived rows');
CALL tap.log_count_is('t.ec', 'retention', 'ok', 12, 'c: four statements for each of the three partitions');
CALL tap.log_count_is('t.ec', 'retention', 'error', 1, 'c: no new error');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''ec''', '0',
                  'c: the clean run sets maintenance_last_run');
CALL tap.query_is('SELECT COUNT(*) FROM t.ec', '2', 'c: the parent holds the rows of the two remaining days');

-- case d: retention_keep_index = 0. Index names are read from the parent table when the archive is new, so the
-- archive of p20261111 loses ix_created_payload and ix_payload in one ALTER, and the primary key stays.
-- The archive of p20261110 was filled by an EXCHANGE of an interrupted run (it holds rows, the partition is
-- empty): the run drops the partition and, as the archive has the columns of the table, its secondary indexes.
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.ed_p20261110 LIKE t.ed;
ALTER TABLE t.ed_p20261110 REMOVE PARTITIONING;
ALTER TABLE t.ed EXCHANGE PARTITION p20261110 WITH TABLE t.ed_p20261110;
CALL tap.set_now('2026-11-13 12:00:00');
CALL partman.run_maintenance_table('t.ed', NULL, FALSE);
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ed'' AND PARTITION_NAME <= ''p20261112''',
                  'p20261112', 'd: both expired partitions are gone');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ed_p20261111'' AND INDEX_NAME <> ''PRIMARY''',
                  '0', 'd: the new archive has no secondary index');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ed_p20261111'' AND INDEX_NAME = ''PRIMARY''',
                  'id,created_at', 'd: the primary key of the new archive stays');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ed'' AND action = ''retention'' AND status = ''ok''
                    AND statement LIKE ''ALTER TABLE `t`.`ed_p20261111` DROP INDEX `ix_created_payload`, DROP INDEX `ix_payload`''',
                  '1', 'd: one ALTER, with the names of the parent indexes in name order');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ed_p20261110'' AND INDEX_NAME <> ''PRIMARY''',
                  '0', 'd: the archive filled by the interrupted EXCHANGE loses its secondary indexes too');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ed'' AND status = ''ok'' AND statement LIKE
                    ''ALTER TABLE `t`.`ed_p20261110` DROP INDEX `ix_created_payload`, DROP INDEX `ix_payload`''',
                  '1', 'd: in one ALTER, read from the archive');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ed'' AND INDEX_NAME <> ''PRIMARY''', '2',
                  'd: the parent keeps its indexes');
CALL tap.log_count_is('t.ed', 'retention', 'ok', 7, 'd: drop and drop index for the first partition, five statements for the second');
CALL tap.log_count_is('t.ed', 'retention', 'error', 0, 'd: no retention error');
CALL tap.query_is('SELECT CONCAT_WS('','', (SELECT COUNT(*) FROM t.ed_p20261110), (SELECT COUNT(*) FROM t.ed_p20261111))',
                  '2,1', 'd: archived rows');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''ed''', '0',
                  'd: maintenance_last_run is set');

-- case e: dry run with the setup of case a. It logs the plan (status dry_run) and changes nothing; the plan does
-- not see that the EXCHANGE of the first partition would fail.
CREATE TABLE t.ee_p20261110 (x INT);
CALL partman.run_maintenance_table('t.ee', NULL, TRUE);
CALL tap.log_count_is('t.ee', 'retention', 'dry_run', 6, 'e: the plan: exchange and drop, then create, remove partitioning, exchange, drop');
CALL tap.log_count_is('t.ee', 'retention', 'ok', 0, 'e: no retention statement ran');
CALL tap.log_count_is('t.ee', 'retention', 'error', 0, 'e: no retention error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ee'' AND action = ''retention'' AND status = ''dry_run''
                    AND statement LIKE ''ALTER TABLE `t`.`ee` EXCHANGE PARTITION `p20261110` WITH TABLE `t`.`ee_p20261110`''',
                  '1', 'e: the plan includes the EXCHANGE that fails for real');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ee'' AND PARTITION_NAME <= ''p20261112''',
                  'p20261110,p20261111,p20261112', 'e: no partition was removed');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^ee_p''',
                  '1', 'e: no archive table was created');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME) FROM information_schema.COLUMNS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ee_p20261110''', 'x', 'e: the other table is untouched');
CALL tap.query_is('SELECT maintenance_last_run = ''2026-11-01 00:00:00'' FROM partman.part_config WHERE table_name = ''ee''', '1',
                  'e: maintenance_last_run is unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM t.ee', '6', 'e: no row left the table');
CALL partman.run_maintenance_table('t.ee', NULL, FALSE);
CALL tap.log_count_is('t.ee', 'retention', 'error', 1, 'e: the real run then fails once');
CALL tap.log_count_is('t.ee', 'retention', 'ok', 4, 'e: and archived the second partition after it');

DROP TABLE t.ee_p20261110;
DROP TABLE t.ea_p20261110;

CALL tap.finish();
