-- retention_keep_table = 1 at volume: 120 expired partitions of one table exchanged into their own archive
-- tables in a single run (the archive branch of _retention_apply loops one partition at a time, unlike the
-- single DROP PARTITION of the plain drop). The existing tests (test-time-retention-keep-table, test-retention-keep-index,
-- test-time-retention-schema, test-archive-resume, test-archive-name-length) cover one to three partitions.
-- New here: volume (150 partitions built by one REORGANIZE, 120 archived in one run, exact table, row and
-- log counts), keep_index and retention_schema over 20 partitions each, a mix of pre-existing archive
-- tables (empty, holding unrelated rows, holding the rows of an interrupted EXCHANGE) among 20 expiring
-- partitions with the run continuing after the one refused partition, the dry run of drop_partition_time over
-- two partitions, and a second full run that changes nothing.
-- Cost: 120 x 4 statements on the big table (the parent shrinks from 151 partitions as it goes) plus 20 x 4, 20 x 5
-- and 17 x 4 on the three small tables (40 partitions each), so the second and third tables expire 20 partitions,
-- not 120, to keep the file short on a slow runner.
-- Clocks: everything is built on 2026-01-01 12:00; the small tables are maintained on 2026-01-22 00:00
-- (cut 2026-01-21, so p20260101 to p20260120 expire), the big one on 2026-05-02 00:00 (cut 2026-05-01, so
-- p20260101 to p20260430 expire). run_maintenance_table does not purge part_log; the one full run_maintenance
-- (step 6) purges rows older than 90 days, which only removes rows already asserted.
CALL tap.plan(70);
CALL tap.set_now('2026-01-01 12:00:00');
SET @partman_quiet = 1;

DROP DATABASE IF EXISTS t_scale_archive;
CREATE DATABASE t_scale_archive;

-- ---------------------------------------------------------------- build
CREATE TABLE t.sc_main (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, payload VARCHAR(32),
  PRIMARY KEY (id, created_at), KEY ix_payload (payload));
CALL tap.lives_ok('CALL partman.create_parent(''t.sc_main'', ''created_at'', ''time'', ''1 day'', 3)', 'create_parent sc_main');
-- an empty table with infinite_time_partitions: target = day of the clock + (premake + 1) days = 2026-05-31
UPDATE partman.part_config SET premake = 149, max_partitions_per_run = 200 WHERE table_name = 'sc_main';
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.sc_main'', 0, 0)', 'one run builds the 150 partitions');
CALL tap.partition_count_is('t', 'sc_main', 151, '150 daily partitions and pmax');
CALL tap.has_partition('t', 'sc_main', 'p20260101', 'first partition is the day of the clock');
CALL tap.has_partition('t', 'sc_main', 'p20260530', 'last partition');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''sc_main''
                    AND statement LIKE ''ALTER TABLE `t`.`sc_main` REORGANIZE PARTITION pmax INTO%''',
                  '1', 'one REORGANIZE created them');
INSERT INTO t.sc_main (created_at, payload) VALUES
  ('2026-01-01 08:00:00', 'a'), ('2026-01-01 09:00:00', 'b'), ('2026-01-01 10:00:00', 'c'),
  ('2026-02-15 08:00:00', 'd'), ('2026-02-15 09:00:00', 'e'),
  ('2026-04-30 08:00:00', 'f'), ('2026-04-30 09:00:00', 'g'), ('2026-04-30 10:00:00', 'h'), ('2026-04-30 11:00:00', 'i'),
  ('2026-05-01 08:00:00', 'j'), ('2026-05-01 09:00:00', 'k'),
  ('2026-05-27 08:00:00', 'l');
-- no new partition in later runs: newest row 05-27 gives target 05-31, the last bound
UPDATE partman.part_config SET premake = 3, infinite_time_partitions = 0, retention = '1 day', retention_keep_table = 1
 WHERE table_name = 'sc_main';

-- three small tables: 40 partitions p20260101 to p20260209, target 2026-02-10
CREATE TABLE t.sc_noidx (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, payload VARCHAR(32),
  PRIMARY KEY (id, created_at), KEY ix_payload (payload));
CREATE TABLE t.sc_schema LIKE t.sc_noidx;
CREATE TABLE t.sc_pre LIKE t.sc_noidx;
CALL partman.create_parent('t.sc_noidx', 'created_at', 'time', '1 day', 3);
CALL partman.create_parent('t.sc_schema', 'created_at', 'time', '1 day', 3);
CALL partman.create_parent('t.sc_pre', 'created_at', 'time', '1 day', 3);
UPDATE partman.part_config SET premake = 39 WHERE table_name IN ('sc_noidx', 'sc_schema', 'sc_pre');
CALL partman.run_maintenance_table('t.sc_noidx', 0, 0);
CALL partman.run_maintenance_table('t.sc_schema', 0, 0);
CALL partman.run_maintenance_table('t.sc_pre', 0, 0);
CALL tap.partition_count_is('t', 'sc_noidx', 41, 'sc_noidx: 40 partitions and pmax');
CALL tap.partition_count_is('t', 'sc_schema', 41, 'sc_schema: 40 partitions and pmax');
CALL tap.partition_count_is('t', 'sc_pre', 41, 'sc_pre: 40 partitions and pmax');
-- newest row 01-25: target 01-29, nothing more is created
INSERT INTO t.sc_noidx (created_at, payload) VALUES
  ('2026-01-05 08:00:00', 'a'), ('2026-01-05 09:00:00', 'b'), ('2026-01-25 08:00:00', 'z');
INSERT INTO t.sc_schema (created_at, payload) VALUES
  ('2026-01-05 08:00:00', 'a'), ('2026-01-05 09:00:00', 'b'), ('2026-01-25 08:00:00', 'z');
INSERT INTO t.sc_pre (created_at, payload) VALUES
  ('2026-01-05 08:00:00', 'a'), ('2026-01-05 09:00:00', 'b'), ('2026-01-10 08:00:00', 'c'), ('2026-01-20 08:00:00', 'd'),
  ('2026-01-21 08:00:00', 'e'), ('2026-01-25 08:00:00', 'z');
UPDATE partman.part_config SET premake = 3, infinite_time_partitions = 0, retention = '1 day', retention_keep_table = 1
 WHERE table_name IN ('sc_noidx', 'sc_schema', 'sc_pre');
UPDATE partman.part_config SET retention_keep_index = 0 WHERE table_name = 'sc_noidx';
UPDATE partman.part_config SET retention_schema = 't_scale_archive' WHERE table_name = 'sc_schema';

-- pre-existing archive tables for sc_pre (all plain)
--   p20260105: empty, partition holds 2 rows        -> reused
--   p20260110: holds an unrelated row, partition holds 1 row -> error, partition kept, loop goes on
--   p20260112: holds a row, partition is empty (run stopped after EXCHANGE) -> only the DROP is left
CREATE TABLE t.sc_pre_p20260105 LIKE t.sc_pre;
ALTER TABLE t.sc_pre_p20260105 REMOVE PARTITIONING;
CREATE TABLE t.sc_pre_p20260110 LIKE t.sc_pre;
ALTER TABLE t.sc_pre_p20260110 REMOVE PARTITIONING;
INSERT INTO t.sc_pre_p20260110 VALUES (777, '2000-01-01 00:00:00', 'x');
CREATE TABLE t.sc_pre_p20260112 LIKE t.sc_pre;
ALTER TABLE t.sc_pre_p20260112 REMOVE PARTITIONING;
INSERT INTO t.sc_pre_p20260112 VALUES (555, '2000-01-01 00:00:00', 'y');

-- ---------------------------------------------------------------- 2. retention_keep_index = 0 (20 partitions)
CALL tap.set_now('2026-01-22 00:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.sc_noidx'', 0, 0)', 'sc_noidx: retention run');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^sc_noidx_p[0-9]+$''', '20', 'sc_noidx: 20 archive tables');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^sc_noidx_p[0-9]+$'' AND INDEX_NAME <> ''PRIMARY''',
                  '0', 'sc_noidx: no secondary index on any archive');
CALL tap.query_is('SELECT COUNT(DISTINCT TABLE_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^sc_noidx_p[0-9]+$'' AND INDEX_NAME = ''PRIMARY''',
                  '20', 'sc_noidx: the primary key stays on every archive');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''sc_noidx'' AND INDEX_NAME = ''ix_payload''',
                  '1', 'sc_noidx: the parent keeps its secondary index');
CALL tap.log_count_is('t.sc_noidx', 'retention', 'ok', 100, 'sc_noidx: create, remove partitioning, exchange, drop, drop index, 20 times');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''sc_noidx'' AND status = ''ok''
                    AND statement = ''ALTER TABLE `t`.`sc_noidx_p20260101` DROP INDEX `ix_payload`''',
                  '1', 'sc_noidx: the DROP INDEX statement');
CALL tap.query_is('SELECT COUNT(*) FROM t.sc_noidx_p20260105', '2', 'sc_noidx: archive holds its rows');
CALL tap.partition_count_is('t', 'sc_noidx', 21, 'sc_noidx: 20 kept partitions and pmax');

-- ---------------------------------------------------------------- 3. retention_schema (20 partitions)
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.sc_schema'', 0, 0)', 'sc_schema: retention run');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t_scale_archive'' AND TABLE_NAME REGEXP ''^sc_schema_p[0-9]+$''',
                  '20', 'sc_schema: 20 archive tables in the other schema');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^sc_schema_p[0-9]+$''', '0', 'sc_schema: none in the parent schema');
CALL tap.query_is('SELECT COUNT(*) FROM t_scale_archive.sc_schema_p20260105', '2', 'sc_schema: archive holds its rows');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t_scale_archive'' AND PARTITION_NAME IS NOT NULL', '0', 'sc_schema: archives are not partitioned');
CALL tap.log_count_is('t.sc_schema', 'retention', 'ok', 80, 'sc_schema: create, remove partitioning, exchange, drop, 20 times');
CALL tap.partition_count_is('t', 'sc_schema', 21, 'sc_schema: 20 kept partitions and pmax');
CALL tap.query_is('SELECT COUNT(DISTINCT TABLE_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t_scale_archive'' AND INDEX_NAME = ''ix_payload''', '20',
                  'sc_schema: keep_index = 1 keeps the index on every archive');

-- ---------------------------------------------------------------- 4. pre-existing archive tables (20 partitions)
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.sc_pre'', 0, 0)', 'sc_pre: retention run does not raise');
CALL tap.log_count_is('t.sc_pre', 'retention', 'error', 1, 'sc_pre: one retention error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''sc_pre'' AND status = ''error''
                    AND message = ''archive table `t`.`sc_pre_p20260110` already exists and holds rows; partition p20260110 not archived; move or empty that table''',
                  '1', 'sc_pre: the error names the table and the partition');
CALL tap.log_count_is('t.sc_pre', 'retention', 'ok', 71, 'sc_pre: 17 x 4, the reused empty archive 2 (exchange, drop), the filled one 1 (drop)');
CALL tap.partitions_are('t', 'sc_pre',
  'p20260110,p20260121,p20260122,p20260123,p20260124,p20260125,p20260126,p20260127,p20260128,p20260129,p20260130,p20260131,p20260201,p20260202,p20260203,p20260204,p20260205,p20260206,p20260207,p20260208,p20260209,pmax',
  'sc_pre: every other expired partition is gone, p20260110 is kept');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^sc_pre_p[0-9]+$''', '20', 'sc_pre: 20 archive tables, 3 of them pre-existing');
CALL tap.query_is('SELECT COUNT(*) FROM t.sc_pre_p20260105', '2', 'sc_pre: the empty archive was reused and holds the partition rows');
CALL tap.query_is('SELECT GROUP_CONCAT(id) FROM t.sc_pre_p20260110', '777', 'sc_pre: the archive with rows is untouched');
CALL tap.partition_rows_is('t', 'sc_pre', 'p20260110', 1, 'sc_pre: its partition still holds its row');
CALL tap.query_is('SELECT GROUP_CONCAT(id) FROM t.sc_pre_p20260112', '555', 'sc_pre: archive of the interrupted EXCHANGE keeps its row, nothing added');
CALL tap.query_is('SELECT COUNT(*) FROM t.sc_pre_p20260120', '1', 'sc_pre: partitions after the refused one are still archived');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''sc_pre''', '1',
                  'sc_pre: maintenance_last_run is NULL after the error');
CALL partman.run_maintenance_table('t.sc_pre', 0, 0);
CALL tap.log_count_is('t.sc_pre', 'retention', 'error', 2, 'sc_pre: the same error again');
CALL tap.log_count_is('t.sc_pre', 'retention', 'ok', 71, 'sc_pre: nothing else done');
CALL tap.partition_count_is('t', 'sc_pre', 22, 'sc_pre: partitions unchanged');

-- the full run of step 6 must leave the small tables alone
UPDATE partman.part_config SET automatic_maintenance = 0 WHERE table_name IN ('sc_noidx', 'sc_schema', 'sc_pre');

-- ---------------------------------------------------------------- 1. 120 partitions in one run
CALL tap.set_now('2026-05-02 00:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.sc_main'', 0, 0)', 'sc_main: retention run');
CALL tap.partitions_are('t', 'sc_main',
  'p20260501,p20260502,p20260503,p20260504,p20260505,p20260506,p20260507,p20260508,p20260509,p20260510,p20260511,p20260512,p20260513,p20260514,p20260515,p20260516,p20260517,p20260518,p20260519,p20260520,p20260521,p20260522,p20260523,p20260524,p20260525,p20260526,p20260527,p20260528,p20260529,p20260530,pmax',
  'sc_main: 120 partitions gone, 30 and pmax remain');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^sc_main_p[0-9]+$''', '120', 'sc_main: 120 archive tables');
CALL tap.query_is('SELECT CONCAT(MIN(TABLE_NAME), '','', MAX(TABLE_NAME)) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^sc_main_p[0-9]+$''',
                  'sc_main_p20260101,sc_main_p20260430', 'sc_main: first and last archive');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^sc_main_p[0-9]+$'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'sc_main: no archive is partitioned');
CALL tap.query_is('SELECT COUNT(*) FROM t.sc_main_p20260101', '3', 'sc_main: first expired partition rows');
CALL tap.query_is('SELECT COUNT(*) FROM t.sc_main_p20260215', '2', 'sc_main: middle partition rows');
CALL tap.query_is('SELECT COUNT(*) FROM t.sc_main_p20260430', '4', 'sc_main: last expired partition rows');
CALL tap.query_is('SELECT COUNT(*) FROM t.sc_main_p20260102', '0', 'sc_main: an empty partition gives an empty archive');
CALL tap.query_is('SELECT COUNT(*) FROM t.sc_main', '3', 'sc_main: the parent lost the 9 archived rows');
CALL tap.partition_rows_is('t', 'sc_main', 'p20260501', 2, 'sc_main: first kept partition keeps its rows');
CALL tap.log_count_is('t.sc_main', 'retention', 'ok', 480, 'sc_main: create, remove partitioning, exchange, drop, 120 times');
CALL tap.log_count_is('t.sc_main', NULL, 'error', 0, 'sc_main: no error');
CALL tap.query_is('SELECT COUNT(DISTINCT TABLE_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^sc_main_p[0-9]+$'' AND INDEX_NAME = ''ix_payload''',
                  '120', 'sc_main: keep_index = 1 keeps the index on every archive');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''sc_main''', '0',
                  'sc_main: maintenance_last_run set');

-- ---------------------------------------------------------------- 6. a second full run changes nothing
SELECT CONCAT(COUNT(*), ':', SUM(CRC32(PARTITION_NAME))) INTO @sc_fp FROM information_schema.PARTITIONS
 WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'sc_main';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'second full run');
CALL tap.query_is('SELECT CONCAT(COUNT(*), '':'', SUM(CRC32(PARTITION_NAME))) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''sc_main''', @sc_fp, 'second run: same partitions');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^sc_main_p[0-9]+$''', '120', 'second run: same archive tables');
CALL tap.log_count_is('t.sc_main', 'retention', NULL, 480, 'second run: no new retention statement');
CALL tap.query_is('SELECT COUNT(*) FROM t.sc_main', '3', 'second run: same rows');
CALL tap.partition_count_is('t', 'sc_pre', 22, 'second run: tables with automatic_maintenance = 0 left alone');

-- ---------------------------------------------------------------- 5. dry run through drop_partition_time
-- cut = 2026-05-03 00:00: p20260501 and p20260502 would expire
CALL tap.set_now('2026-05-04 00:00:00');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.sc_main'', ''1 day'', 1, NULL, 1)', 'dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '8', 'dry run: four statements for each of two partitions');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result
                    WHERE statement = ''CREATE TABLE `t`.`sc_main_p20260501` LIKE `t`.`sc_main`''', '1', 'dry run: CREATE TABLE LIKE as the code writes it');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result
                    WHERE statement LIKE ''ALTER TABLE `t`.`sc_main` EXCHANGE PARTITION %''', '2', 'dry run: one EXCHANGE per partition');
CALL tap.partition_count_is('t', 'sc_main', 31, 'dry run: partitions unchanged');
CALL tap.hasnt_table('t', 'sc_main_p20260501', 'dry run: no archive table created');
CALL tap.log_count_is('t.sc_main', 'retention', 'dry_run', 8, 'dry run: logged');
CALL tap.partition_rows_is('t', 'sc_main', 'p20260501', 2, 'dry run: rows still in the partition');

DROP DATABASE t_scale_archive;
CALL tap.finish();
