-- Volume: the id side of the engine and partition_gap_fill with hundreds of partitions. What is new here
-- is the size, not the rules (test-create-partition-id, test-id-retention, test-max-partitions, test-id-gap-fill
-- and test-time-gap-fill cover the rules with a handful of partitions; time-table premake and retention at
-- volume are in other files).
--   A  id table, interval 1000: create_partition_id for 700 partitions in one call (two statements, 400 + 300),
--      rows in the first, last and boundary partitions, maintenance after a high id, id retention expiring 500
--      partitions in one DROP, and max_partitions_per_run lower than the need (error and alert, nothing created).
--   B  daily time table written by hand with a 300-day partition and a 4-day partition: partition_gap_fill dry
--      run, real run (one REORGANIZE per gap), no hole left, rows in the partition of their own day, second run.
CALL tap.plan(86);
SET @partman_quiet = 1;

-- ---------------------------------------------------------------------------------------------------------
-- A. id table
-- ---------------------------------------------------------------------------------------------------------
CREATE TABLE t.items (id BIGINT NOT NULL, note VARCHAR(20) NULL, PRIMARY KEY (id));
CALL partman.create_parent('t.items', 'id', 'id', '1000', 1);
CALL tap.partitions_are('t', 'items', 'p0,p1000,pmax', 'setup: premake 1 on an empty table, last bound 2000');
UPDATE partman.part_config SET max_partitions_per_run = 1000 WHERE table_name = 'items';

-- 1. up to id 701500: (701500 - 2000) DIV 1000 + 1 = 700 partitions, p2000 .. p701000, in two statements (400 + 300)
CALL tap.lives_ok('CALL partman.create_partition_id(''t.items'', 701500)', 'create_partition_id for 700 partitions in one call');
CALL tap.partition_count_is('t', 'items', 703, 'p0, p1000, 700 new ones and pmax');
CALL tap.partition_bound_is('t', 'items', 'p2000', '3000', 'first new partition');
CALL tap.partition_bound_is('t', 'items', 'p701000', '702000', 'last new partition');
CALL tap.query_is('SELECT PARTITION_NAME FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''items''
                    AND PARTITION_NAME IS NOT NULL ORDER BY PARTITION_ORDINAL_POSITION DESC LIMIT 1',
                  'pmax', 'pmax is still the last partition');
CALL tap.query_is('SELECT COUNT(*) FROM (SELECT CAST(PARTITION_DESCRIPTION AS SIGNED) AS b,
                           LAG(CAST(PARTITION_DESCRIPTION AS SIGNED)) OVER (ORDER BY PARTITION_ORDINAL_POSITION) AS prev
                      FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''items'' AND PARTITION_DESCRIPTION <> ''MAXVALUE'') AS x
                    WHERE prev IS NOT NULL AND b - prev <> 1000',
                  '0', 'every bound is exactly one interval after the one before');
-- the statement text is cut in the log at 16000 characters ('_log'): 400 pieces are longer than that
CALL tap.log_count_is('t.items', 'create_partition', 'ok', 2, 'two statements logged: 400 partitions, then 300');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''create_partition'' AND status = ''ok''
                      AND statement LIKE ''%REORGANIZE PARTITION pmax INTO (PARTITION `p2000` VALUES LESS THAN (3000), %''
                      AND CHAR_LENGTH(statement) = 16004 AND RIGHT(statement, 4) = '' ...''',
                  '1', 'first statement (p2000 on, 400 pieces) is cut at 16000 characters in the log');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''create_partition'' AND status = ''ok''
                      AND statement LIKE ''%REORGANIZE PARTITION pmax INTO (PARTITION `p402000` VALUES LESS THAN (403000), %PARTITION `p701000` VALUES LESS THAN (702000), PARTITION pmax VALUES LESS THAN (MAXVALUE))''',
                  '1', 'second statement: p402000 .. p701000 (300 pieces) and pmax');

-- 2. rows at the edges
INSERT INTO t.items (id) VALUES (10), (1000), (2000), (2999), (3000), (499999), (500000), (701000), (701999);
CALL tap.partition_rows_is('t', 'items', 'p0', 1, 'id 10 in p0');
CALL tap.partition_rows_is('t', 'items', 'p1000', 1, 'id 1000 in the partition that starts there');
CALL tap.partition_rows_is('t', 'items', 'p2000', 2, 'ids 2000 (first new bound) and 2999 (bound - 1) in p2000');
CALL tap.partition_rows_is('t', 'items', 'p3000', 1, 'id 3000 in p3000');
CALL tap.partition_rows_is('t', 'items', 'p499000', 1, 'id 499999 in p499000');
CALL tap.partition_rows_is('t', 'items', 'p500000', 1, 'id 500000 in p500000');
CALL tap.partition_rows_is('t', 'items', 'p701000', 2, 'ids 701000 and 701999 in the last new partition');
CALL tap.partition_rows_is('t', 'items', 'pmax', 0, 'pmax empty');

-- 3. maintenance after a high id: MAX 705000, target (705 + 1 + premake 1) * 1000 = 707000, last bound 702000
INSERT INTO t.items (id) VALUES (705000);
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.items'', NULL, FALSE)', 'maintenance with id 705000 waiting in pmax');
CALL tap.partition_count_is('t', 'items', 708, 'five partitions added: p702000 .. p706000');
CALL tap.partition_bound_is('t', 'items', 'p706000', '707000', 'last bound = the partition of MAX(id) plus premake');
CALL tap.hasnt_partition('t', 'items', 'p707000', 'nothing beyond');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''premake'' AND status = ''ok'' AND statement =
                    ''ALTER TABLE `t`.`items` REORGANIZE PARTITION pmax INTO (PARTITION `p702000` VALUES LESS THAN (703000), PARTITION `p703000` VALUES LESS THAN (704000), PARTITION `p704000` VALUES LESS THAN (705000), PARTITION `p705000` VALUES LESS THAN (706000), PARTITION `p706000` VALUES LESS THAN (707000), PARTITION pmax VALUES LESS THAN (MAXVALUE))''',
                  '1', 'one REORGANIZE of pmax with exactly those five');
CALL tap.log_count_is('t.items', 'premake', 'ok', 1, 'one premake row');
CALL tap.partition_rows_is('t', 'items', 'p705000', 1, 'the row left pmax');
CALL tap.partition_rows_is('t', 'items', 'pmax', 0, 'pmax empty again');

-- 4. retention 205000: cut = 705000 - 205000 = 500000; a partition expires when its upper bound <= the cut,
--    that is p0 .. p499000 (500 partitions, bounds 1000 .. 500000); p500000 (bound 501000) stays
UPDATE partman.part_config SET retention = '205000', retention_keep_table = 0 WHERE table_name = 'items';
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.items'', NULL, FALSE)', 'maintenance with retention');
CALL tap.partition_count_is('t', 'items', 208, '708 - 500 = 207 partitions and pmax');
CALL tap.query_is('SELECT PARTITION_NAME FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''items''
                    AND PARTITION_NAME IS NOT NULL ORDER BY PARTITION_ORDINAL_POSITION LIMIT 1',
                  'p500000', 'oldest remaining partition');
CALL tap.hasnt_partition('t', 'items', 'p499000', 'bound 500000 equals the cut: dropped');
CALL tap.log_count_is('t.items', 'retention', 'ok', 1, 'one DROP PARTITION statement for all 500');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''ok''
                      AND statement LIKE ''ALTER TABLE `t`.`items` DROP PARTITION `p0`, `p1000`, `p2000`, %, `p498000`, `p499000`''',
                  '1', 'the statement lists p0 .. p499000');
CALL tap.query_is('SELECT COUNT(*) FROM t.items', '4', 'rows left: 500000, 701000, 701999, 705000');
CALL tap.query_is('SELECT MIN(id) FROM t.items', '500000', 'the oldest row sits in the oldest partition');
CALL tap.partition_rows_is('t', 'items', 'pmax', 0, 'pmax empty and last');

-- 5. max_partitions_per_run (100) lower than the need
UPDATE partman.part_config SET max_partitions_per_run = 100 WHERE table_name = 'items';
-- last bound 707000, until 856000: (856000 - 707000) DIV 1000 + 1 = 150 partitions
CALL tap.throws_ok('CALL partman.create_partition_id(''t.items'', 856000)',
                   '^partman: 150 partitions needed, more than max_partitions_per_run \\(100\\); nothing created',
                   'create_partition_id refuses 150 partitions');
CALL tap.partition_count_is('t', 'items', 208, 'nothing created');
CALL tap.log_count_is('t.items', 'create_partition', 'ok', 2, 'and nothing new logged');
-- MAX 900000: target 902000, 195 partitions needed from 707000
INSERT INTO t.items (id) VALUES (900000);
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.items'', NULL, FALSE)', 'maintenance beyond the limit does not fail');
CALL tap.partition_count_is('t', 'items', 208, 'maintenance created nothing');
CALL tap.query_is('SELECT message FROM partman.part_log WHERE action = ''premake'' AND status = ''alert''',
                  'more than max_partitions_per_run (100) partitions needed; nothing created. Check pmax for bad rows or raise the limit.',
                  'premake alert, exact text');
CALL tap.log_count_is('t.items', 'premake', 'alert', 1, 'one alert');
CALL tap.log_count_is('t.items', 'premake', 'ok', 1, 'no new premake statement');
-- retention 205000 measured from 900000 would remove p500000 .. p694000: it is skipped with the premake
CALL tap.query_is('SELECT message FROM partman.part_log WHERE action = ''retention'' AND status = ''alert''',
                  'skipped: MAX(id) = 900000 is more than max_partitions_per_run (100) partitions ahead and retention is measured from it. Check pmax for bad rows or raise the limit.',
                  'retention alert, exact text');
CALL tap.log_count_is('t.items', 'retention', 'ok', 1, 'no new DROP PARTITION');
CALL tap.has_partition('t', 'items', 'p500000', 'the oldest partition is still there');
CALL tap.log_count_is('t.items', 'check_pmax', 'alert', 2, 'the row in pmax was reported by both runs with a row there');
CALL tap.partition_rows_is('t', 'items', 'pmax', 1, 'id 900000 still in pmax');

-- ---------------------------------------------------------------------------------------------------------
-- B. partition_gap_fill at volume
-- ---------------------------------------------------------------------------------------------------------
CALL tap.set_now('2026-11-10 12:00:00');

-- ten daily partitions, pwide = 2026-01-11 .. 2026-11-06 (300 days), two daily ones, psmall = 11-09 .. 11-12
-- (4 days), pmax. The last bound (11-13) is past today + premake, so adoption adds nothing.
CREATE TABLE t.g (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS(created_at) (
    PARTITION p20260101 VALUES LESS THAN ('2026-01-02 00:00:00'),
    PARTITION p20260102 VALUES LESS THAN ('2026-01-03 00:00:00'),
    PARTITION p20260103 VALUES LESS THAN ('2026-01-04 00:00:00'),
    PARTITION p20260104 VALUES LESS THAN ('2026-01-05 00:00:00'),
    PARTITION p20260105 VALUES LESS THAN ('2026-01-06 00:00:00'),
    PARTITION p20260106 VALUES LESS THAN ('2026-01-07 00:00:00'),
    PARTITION p20260107 VALUES LESS THAN ('2026-01-08 00:00:00'),
    PARTITION p20260108 VALUES LESS THAN ('2026-01-09 00:00:00'),
    PARTITION p20260109 VALUES LESS THAN ('2026-01-10 00:00:00'),
    PARTITION p20260110 VALUES LESS THAN ('2026-01-11 00:00:00'),
    PARTITION pwide VALUES LESS THAN ('2026-11-07 00:00:00'),
    PARTITION p20261107 VALUES LESS THAN ('2026-11-08 00:00:00'),
    PARTITION p20261108 VALUES LESS THAN ('2026-11-09 00:00:00'),
    PARTITION psmall VALUES LESS THAN ('2026-11-13 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.g', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.g (created_at) VALUES ('2026-01-05 12:00:00'), ('2026-01-11 00:00:00'), ('2026-01-12 10:00:00'),
  ('2026-06-15 12:00:00'), ('2026-11-06 23:59:59'), ('2026-11-07 00:00:00'), ('2026-11-09 08:00:00'), ('2026-11-11 23:00:00');
UPDATE partman.part_config SET max_partitions_per_run = 400 WHERE table_name = 'g';
CALL tap.partitions_are('t', 'g', 'p20260101,p20260102,p20260103,p20260104,p20260105,p20260106,p20260107,p20260108,p20260109,p20260110,pwide,p20261107,p20261108,psmall,pmax',
                        'setup: adopted as it was, 15 partitions with two wide ones');
CALL tap.partition_rows_is('t', 'g', 'pwide', 4, 'four rows in the wide partition');
CALL tap.partition_rows_is('t', 'g', 'psmall', 2, 'two rows in the small one');
-- adjacent pairs of bounds that are not one day apart (the description of a DATETIME bound is quoted: 'YYYY-MM-DD hh:mm:ss')
CALL tap.query_is('SELECT COUNT(*) FROM (SELECT PARTITION_DESCRIPTION AS d,
                           LAG(PARTITION_DESCRIPTION) OVER (ORDER BY PARTITION_ORDINAL_POSITION) AS prev
                      FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''g'' AND PARTITION_DESCRIPTION <> ''MAXVALUE'') AS x
                    WHERE prev IS NOT NULL AND DATEDIFF(SUBSTRING(d, 2, 19), SUBSTRING(prev, 2, 19)) <> 1',
                  '2', 'two holes before: 300 days and 4 days');

-- 6. dry run: one statement per gap, in partition order
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.g'', 1)', 'dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '2', 'one row per gap');
CALL tap.query_is('SELECT (CHAR_LENGTH(statement) - CHAR_LENGTH(REPLACE(statement, '' VALUES LESS THAN ('', ''''))) DIV 19
                     FROM partman.partman_result WHERE statement LIKE ''%REORGANIZE PARTITION `pwide` %''',
                  '300', 'the wide gap is one statement with 300 pieces');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE
                    statement LIKE ''ALTER TABLE `t`.`g` REORGANIZE PARTITION `pwide` INTO (PARTITION `p20260111` VALUES LESS THAN (''''2026-01-12 00:00:00''''), PARTITION `p20260112` VALUES LESS THAN (''''2026-01-13 00:00:00''''), %''
                    AND statement LIKE ''%, PARTITION `p20261105` VALUES LESS THAN (''''2026-11-06 00:00:00''''), PARTITION `p20261106` VALUES LESS THAN (''''2026-11-07 00:00:00''''))''',
                  '1', 'first and last pieces of the wide gap, the last one ends at the old bound');
CALL tap.query_is('SELECT statement FROM partman.partman_result WHERE statement LIKE ''%REORGANIZE PARTITION `psmall` %''',
                  'ALTER TABLE `t`.`g` REORGANIZE PARTITION `psmall` INTO (PARTITION `p20261109` VALUES LESS THAN (''2026-11-10 00:00:00''), PARTITION `p20261110` VALUES LESS THAN (''2026-11-11 00:00:00''), PARTITION `p20261111` VALUES LESS THAN (''2026-11-12 00:00:00''), PARTITION `p20261112` VALUES LESS THAN (''2026-11-13 00:00:00''))',
                  'the small gap, exact statement');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE action = ''gap_fill'' AND message IS NULL', '2', 'action gap_fill, no message');
CALL tap.partition_count_is('t', 'g', 15, 'dry run changed nothing');
CALL tap.log_count_is('t.g', 'gap_fill', 'dry_run', 2, 'dry run logged twice');

-- 7. for real: 15 - 2 + 300 + 4 = 317 partitions
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.g'', 0)', 'split both gaps');
CALL tap.partition_count_is('t', 'g', 317, '10 + 300 + 2 + 4 daily partitions and pmax');
CALL tap.query_is('SELECT COUNT(*) FROM (SELECT PARTITION_DESCRIPTION AS d,
                           LAG(PARTITION_DESCRIPTION) OVER (ORDER BY PARTITION_ORDINAL_POSITION) AS prev
                      FROM information_schema.PARTITIONS
                     WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''g'' AND PARTITION_DESCRIPTION <> ''MAXVALUE'') AS x
                    WHERE prev IS NOT NULL AND DATEDIFF(SUBSTRING(d, 2, 19), SUBSTRING(prev, 2, 19)) <> 1',
                  '0', 'no hole left: every bound is one day after the one before');
CALL tap.hasnt_partition('t', 'g', 'pwide', 'pwide replaced');
CALL tap.hasnt_partition('t', 'g', 'psmall', 'psmall replaced');
CALL tap.partition_bound_is('t', 'g', 'p20260111', '''2026-01-12 00:00:00''', 'first piece of the wide gap');
CALL tap.partition_bound_is('t', 'g', 'p20261106', '''2026-11-07 00:00:00''', 'last piece of the wide gap ends at the old bound');
CALL tap.partition_bound_is('t', 'g', 'p20261112', '''2026-11-13 00:00:00''', 'last piece of the small gap ends at the old bound');
CALL tap.partition_rows_is('t', 'g', 'p20260111', 1, 'row on the lower bound of the wide gap');
CALL tap.partition_rows_is('t', 'g', 'p20260112', 1, 'row of 01-12');
CALL tap.partition_rows_is('t', 'g', 'p20260615', 1, 'row from the middle of the gap, in its own day');
CALL tap.partition_rows_is('t', 'g', 'p20261106', 1, 'row of the last second of the gap');
CALL tap.partition_rows_is('t', 'g', 'p20260105', 1, 'daily partition before the gap untouched');
CALL tap.partition_rows_is('t', 'g', 'p20261107', 1, 'daily partition after the gap untouched');
CALL tap.partition_rows_is('t', 'g', 'p20261109', 1, 'row of 11-09 in the small gap');
CALL tap.partition_rows_is('t', 'g', 'p20261111', 1, 'row of 11-11 in the small gap');
CALL tap.partition_rows_is('t', 'g', 'p20261110', 0, 'empty piece of the small gap');
CALL tap.partition_rows_is('t', 'g', 'p20260113', 0, 'empty piece of the wide gap');
CALL tap.query_is('SELECT COUNT(*) FROM t.g', '8', 'no row lost');
CALL tap.log_count_is('t.g', 'gap_fill', 'ok', 2, 'one logged statement per gap');
CALL tap.log_count_is('t.g', 'gap_fill', 'alert', 0, 'no refusal');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''gap_fill'' AND status = ''ok''
                      AND CHAR_LENGTH(statement) = 16004 AND RIGHT(statement, 4) = '' ...''',
                  '1', 'the 300-piece statement is cut at 16000 characters in the log, the small one is whole');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '2', 'real run also leaves both statements in partman_result');

-- 8. second run
CALL partman.partition_gap_fill('t.g', 0);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'second run: nothing to split');
CALL tap.log_count_is('t.g', 'gap_fill', 'ok', 2, 'nothing more logged');
CALL tap.partition_count_is('t', 'g', 317, 'same partitions');

CALL tap.finish();
