-- mixed-case names with a space or a dash, backtick-quoted: schema `Mixed-Db One`, tables `MixedCase Tbl` (time,
-- control column `Created At`, retention by EXCHANGE into `MixedCase Tbl_p20261110`) and `Seq-Tbl` (id, control
-- column `Seq No`, retention by DROP). Case is kept as typed (safe for lower_case_table_names = 0).
CALL tap.plan(23);
CALL tap.set_now('2026-11-10 12:00:00');
DROP DATABASE IF EXISTS `Mixed-Db One`;
CREATE DATABASE `Mixed-Db One`;

CREATE TABLE `Mixed-Db One`.`MixedCase Tbl` (`Row Id` BIGINT NOT NULL AUTO_INCREMENT, `Created At` DATETIME NOT NULL,
  `Pay-Load` VARCHAR(20), PRIMARY KEY (`Row Id`, `Created At`));
CALL tap.lives_ok('CALL partman.create_parent(''`Mixed-Db One`.`MixedCase Tbl`'', ''Created At'', ''time'', ''1 day'', 2)', 'create_parent, time');
CALL tap.query_is('SELECT CONCAT_WS(''|'', table_schema, table_name, control_column, partition_interval, premake)
                     FROM partman.part_config WHERE table_name = ''MixedCase Tbl''',
                  'Mixed-Db One|MixedCase Tbl|Created At|1 day|2', 'part_config keeps names as typed');
CALL tap.partitions_are('Mixed-Db One', 'MixedCase Tbl', 'p20261110,p20261111,p20261112,pmax', 'initial layout');
CALL tap.partition_bound_is('Mixed-Db One', 'MixedCase Tbl', 'p20261110', '''2026-11-11 00:00:00''', 'first bound');
CALL tap.query_is('SELECT REPLACE(PARTITION_EXPRESSION, ''`'', '''') FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''Mixed-Db One'' AND TABLE_NAME = ''MixedCase Tbl'' AND PARTITION_ORDINAL_POSITION = 1',
                  'Created At', 'partitioned by the control column with a space');

CREATE TABLE `Mixed-Db One`.`Seq-Tbl` (`Seq No` BIGINT NOT NULL, `Pay Load` VARCHAR(10), PRIMARY KEY (`Seq No`));
CALL tap.lives_ok('CALL partman.create_parent(''`Mixed-Db One`.`Seq-Tbl`'', ''Seq No'', ''id'', ''100'', 1)', 'create_parent, id');
CALL tap.query_is('SELECT CONCAT_WS(''|'', table_schema, table_name, control_column, partition_interval, premake)
                     FROM partman.part_config WHERE table_name = ''Seq-Tbl''',
                  'Mixed-Db One|Seq-Tbl|Seq No|100|1', 'part_config row of the id table');
CALL tap.partitions_are('Mixed-Db One', 'Seq-Tbl', 'p0,p100,pmax', 'id layout');

INSERT INTO `Mixed-Db One`.`MixedCase Tbl` (`Created At`) VALUES ('2026-11-10 08:00:00'), ('2026-11-11 08:00:00'), ('2026-11-12 08:00:00');
INSERT INTO `Mixed-Db One`.`Seq-Tbl` (`Seq No`) VALUES (50), (150);
CALL tap.partition_rows_is('Mixed-Db One', 'MixedCase Tbl', 'p20261112', 1, 'row of the 12th');
CALL tap.partition_rows_is('Mixed-Db One', 'Seq-Tbl', 'p100', 1, 'id 150');

-- premake for both tables in one run
CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance');
CALL tap.partitions_are('Mixed-Db One', 'MixedCase Tbl', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'time premake');
CALL tap.partitions_are('Mixed-Db One', 'Seq-Tbl', 'p0,p100,p200,pmax', 'id premake from MAX = 150');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions WHERE table_schema = ''Mixed-Db One'' AND table_name = ''MixedCase Tbl''',
                  '6', 'view partitions joins on the names');

-- retention: time by EXCHANGE (cut 2026-11-11 12:00), id by DROP (cut = 150 - 50 = 100)
UPDATE partman.part_config SET retention = '1 day', retention_keep_table = 1 WHERE table_name = 'MixedCase Tbl';
UPDATE partman.part_config SET retention = '50', retention_keep_table = 0 WHERE table_name = 'Seq-Tbl';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance with retention');
CALL tap.partitions_are('Mixed-Db One', 'MixedCase Tbl', 'p20261111,p20261112,p20261113,p20261114,pmax', 'p20261110 left the table');
CALL tap.has_table('Mixed-Db One', 'MixedCase Tbl_p20261110', 'archive table named after table and partition');
CALL tap.query_is('SELECT COUNT(*) FROM `Mixed-Db One`.`MixedCase Tbl_p20261110`', '1', 'archive holds the row');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''ok'' AND statement =
                    ''ALTER TABLE `Mixed-Db One`.`MixedCase Tbl` EXCHANGE PARTITION `p20261110` WITH TABLE `Mixed-Db One`.`MixedCase Tbl_p20261110`''',
                  '1', 'EXCHANGE statement quotes every name');
CALL tap.partitions_are('Mixed-Db One', 'Seq-Tbl', 'p100,p200,pmax', 'p0 dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''ok'' AND statement =
                    ''ALTER TABLE `Mixed-Db One`.`Seq-Tbl` DROP PARTITION `p0`''', '1', 'DROP statement quotes every name');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'no error logged');

-- cleanup
DELETE FROM partman.part_config WHERE table_schema = 'Mixed-Db One';
DROP DATABASE `Mixed-Db One`;
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = ''Mixed-Db One''', '0', 'schema removed');

CALL tap.finish();
