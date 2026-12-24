-- One hourly table with 1000 range partitions (plus pmax): the paths whose cost or string length grows with the
-- partition count. Premake, retention and the 8192 guard of maintenance, show_partitions, the partitions and status
-- views, and dump_partitioned_table_definition (a PARTITION BY clause of about 71 KB, past 64 KB).
--
-- Why 1000: maintenance builds the whole gap as ONE `ALTER TABLE ... REORGANIZE PARTITION pmax INTO (...)` and
-- retention drops all expired partitions with ONE `ALTER TABLE ... DROP PARTITION a, b, ...`, so the DDL count stays at
-- two however many partitions there are; 1000 keeps the statement text and the information_schema scans large
-- (the premake statement is about 70 KB) and the run fast on a slow runner. 8192 partitions are never created: the
-- guard is reached through configuration only, by a gap of 7500 partitions that is refused before any DDL.
--
-- Fixed clock arithmetic. create_parent at 2026-01-01 00:30:00 with premake 2: p20260101_000000, _010000, _020000,
-- upper bound 03:00. Partition number i (1-based) has lower bound 2026-01-01 00:00 + (i-1) hours and upper bound
-- + i hours. Maintenance at 2026-02-11 13:30:00: floor 13:00, target = 13:00 + (2 + 1) hours = 16:00, so the
-- last partition has lower bound 15:00 = 2026-01-01 + 1000 hours - 1 hour (41 days 16 hours = 1000 hours).
-- Retention of 397 hours at that clock: cut = 2026-01-26 00:30:00, so partitions with an upper bound at or below
-- it expire: numbers 1..600 (number 600 ends 2026-01-26 00:00:00, number 601 ends 01:00:00).
CALL tap.plan(71);
CALL tap.set_now('2026-01-01 00:30:00');
SET @partman_quiet = 1;

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.ev'', ''created_at'', ''time'', ''1 hour'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'ev', 'p20260101_000000,p20260101_010000,p20260101_020000,pmax', 'initial layout');

-- 1. one run creates the whole gap: 997 new partitions in one statement
UPDATE partman.part_config SET max_partitions_per_run = 1000 WHERE table_name = 'ev';
SET @gcml = @@SESSION.group_concat_max_len;
CALL tap.set_now('2026-02-11 13:30:00');
CALL partman.run_maintenance();
CALL tap.partition_count_is('t', 'ev', 1001, '1000 hourly partitions and pmax');
CALL tap.query_is('SELECT PARTITION_NAME FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''
                      AND PARTITION_ORDINAL_POSITION = 1', 'p20260101_000000', 'first partition');
CALL tap.query_is('SELECT PARTITION_NAME FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''
                      AND PARTITION_ORDINAL_POSITION = 1000', 'p20260211_150000', 'last range partition');
CALL tap.query_is('SELECT PARTITION_NAME FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''
                      AND PARTITION_ORDINAL_POSITION = 1001', 'pmax', 'pmax stays last');
CALL tap.partition_bound_is('t', 'ev', 'p20260101_000000', '''2026-01-01 01:00:00''', 'first bound');
CALL tap.partition_bound_is('t', 'ev', 'p20260211_150000', '''2026-02-11 16:00:00''', 'last bound: premake hours past the current one');
CALL tap.log_count_is('t.ev', 'premake', 'ok', 1, 'one premake statement for the whole gap');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'no error rows');
CALL tap.log_count_is(NULL, NULL, 'alert', 0, 'no alert rows');
CALL tap.query_is('SELECT COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''', '1001', 'all partition names are distinct');
CALL tap.query_is('SELECT COUNT(*) FROM (SELECT PARTITION_NAME AS n, PARTITION_DESCRIPTION AS d,
                         LAG(PARTITION_NAME) OVER (ORDER BY PARTITION_ORDINAL_POSITION) AS pn,
                         LAG(PARTITION_DESCRIPTION) OVER (ORDER BY PARTITION_ORDINAL_POSITION) AS pd
                    FROM information_schema.PARTITIONS
                   WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL) AS x
                  WHERE d <> ''MAXVALUE'' AND (pn >= n OR pd >= d)', '0', 'names and bounds increase with the position');
CALL tap.query_is('SELECT @@SESSION.group_concat_max_len = @gcml', '1', 'group_concat_max_len restored after maintenance');
CALL tap.query_is('SELECT maintenance_last_run IS NOT NULL FROM partman.part_config WHERE table_name = ''ev''', '1', 'run finished without failure');

-- 2. rows spread over the table land in the partition of their hour
INSERT INTO t.ev (created_at) VALUES
  ('2026-01-01 00:10:00'),
  ('2026-01-01 01:00:00'),
  ('2026-01-21 19:00:00'), ('2026-01-21 19:59:59'),
  ('2026-01-25 23:59:59'),
  ('2026-01-26 00:00:00'),
  ('2026-02-11 15:30:00'), ('2026-02-11 15:59:59');
CALL tap.partition_rows_is('t', 'ev', 'p20260101_000000', 1, 'first partition');
CALL tap.partition_rows_is('t', 'ev', 'p20260101_010000', 1, 'a bound belongs to the next partition');
CALL tap.partition_rows_is('t', 'ev', 'p20260121_190000', 2, 'partition 500, both ends of the hour');
CALL tap.partition_rows_is('t', 'ev', 'p20260125_230000', 1, 'partition 600, last second');
CALL tap.partition_rows_is('t', 'ev', 'p20260126_000000', 1, 'partition 601, first second');
CALL tap.partition_rows_is('t', 'ev', 'p20260211_150000', 2, 'last partition');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '8', 'eight rows');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'pmax empty');

-- 3. show_partitions, dump_partitioned_table_definition and the views see every partition
CALL tap.lives_ok('CALL partman.show_partitions(''t.ev'', ''ASC'')', 'show_partitions runs');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1001', 'one row per partition, pmax included');
CALL tap.query_is('SELECT SUM(is_pmax) FROM partman.partman_result', '1', 'only pmax is flagged');
CALL tap.query_is('SELECT COUNT(DISTINCT partition_name) FROM partman.partman_result', '1001', 'distinct names in the result');
CALL tap.query_is('SELECT CONCAT(MIN(`position`), ''-'', MAX(`position`)) FROM partman.partman_result', '1-1001', 'positions 1 to 1001');
CALL tap.query_is('SELECT CONCAT(COALESCE(lower_bound, ''-''), '' / '', upper_bound) FROM partman.partman_result WHERE `position` = 1',
                  '- / 2026-01-01 01:00:00', 'first partition: no lower bound');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result WHERE `position` = 1000',
                  '2026-02-11 15:00:00 / 2026-02-11 16:00:00', 'last range partition bounds');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p20260211_130000',
                  'current partition holds NOW()');

CALL tap.lives_ok('CALL partman.dump_partitioned_table_definition(''t.ev'')', 'dump runs');
CALL tap.query_is('SELECT CHAR_LENGTH(statement) > 65535 FROM partman.partman_result WHERE kind = ''partition_by''', '1',
                  'dump: PARTITION BY clause longer than 64 KB');
CALL tap.query_is('SELECT (CHAR_LENGTH(statement) - CHAR_LENGTH(REPLACE(statement, ''PARTITION `'', ''''))) DIV CHAR_LENGTH(''PARTITION `'')
                     FROM partman.partman_result WHERE kind = ''partition_by''', '1001', 'dump: 1001 partitions in the clause');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY RANGE COLUMNS(`created_at`) (PARTITION `p20260101_000000` VALUES LESS THAN (''''2026-01-01 01:00:00''''), PARTITION `p20260101_010000` %''
                     FROM partman.partman_result WHERE kind = ''partition_by''', '1', 'dump: starts with the first partitions');
CALL tap.query_is('SELECT statement LIKE ''%, PARTITION `p20260211_150000` VALUES LESS THAN (''''2026-02-11 16:00:00''''), PARTITION `pmax` VALUES LESS THAN (MAXVALUE))''
                     FROM partman.partman_result WHERE kind = ''partition_by''', '1', 'dump: not cut, ends with pmax');
CALL tap.query_is('SELECT statement LIKE ''CALL partman.create_partition(''''t.ev'''', ''''created_at'''', ''''1 hour'''', %''
                     FROM partman.partman_result WHERE kind = ''create_partition''', '1', 'dump: create_partition call');
CALL tap.query_is('SELECT statement LIKE ''%max_partitions_per_run = 1000%'' FROM partman.partman_result WHERE kind = ''update_config''', '1',
                  'dump: the raised limit is in the update');
CALL tap.query_is('SELECT @@SESSION.group_concat_max_len = @gcml', '1', 'group_concat_max_len restored after the dump');

CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions WHERE table_schema = ''t'' AND table_name = ''ev''', '1001',
                  'view partitions: one row per partition');
CALL tap.query_is('SELECT COUNT(DISTINCT partition_name) FROM partman.partitions WHERE table_schema = ''t'' AND table_name = ''ev''', '1001',
                  'view partitions: distinct names');
CALL tap.query_is('SELECT SUM(is_pmax) FROM partman.partitions WHERE table_schema = ''t'' AND table_name = ''ev''', '1',
                  'view partitions: one pmax');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partitions
                    WHERE table_schema = ''t'' AND table_name = ''ev'' AND `position` = 1000', '2026-02-11 15:00:00 / 2026-02-11 16:00:00',
                  'view partitions: bounds of the last range partition');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions WHERE table_schema = ''t'' AND table_name = ''ev'' AND lower_bound IS NULL', '1',
                  'view partitions: only the first partition has no lower bound');
CALL tap.query_is('SELECT CONCAT_WS(''|'', `partitions`, partitions_left, oldest_partition, newest_partition) FROM partman.status
                    WHERE table_schema = ''t'' AND table_name = ''ev''', '1001|7191|p20260101_000000|p20260211_150000',
                  'view status: count, distance to 8192, oldest and newest');

-- 6. the 8192 guard (checked here, before retention shrinks the table): a gap of 7500 partitions with
-- the per-run limit raised is refused by maintenance with a logged alert, and nothing is created
-- (1001 existing + 7500 = 8501 > 8192). Clock 2026-12-21 01:30:00: target 04:00 = last bound 2026-02-11 16:00 + 7500 hours.
UPDATE partman.part_config SET max_partitions_per_run = 20000 WHERE table_name = 'ev';
CALL tap.set_now('2026-12-21 01:30:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''premake'' AND status = ''alert''
                      AND message = ''would exceed 8192 partitions (1001 + 7500); nothing created: set retention or drop old partitions''', '1', 'alert with the exact counts');
CALL tap.partition_count_is('t', 'ev', 1001, 'nothing created');
CALL tap.log_count_is('t.ev', 'premake', 'ok', 0, 'no new premake statement (the old row is past log_retention_days at this clock and was purged)');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'still no error rows');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.ev'', ''2026-12-21 00:00:00'')',
                   '^partman: would exceed 8192 partitions [(]1001 [+] [0-9]+[)]; nothing created$', 'create_partition_time refuses the same gap');
CALL tap.partition_count_is('t', 'ev', 1001, 'still 1001 partitions');

-- 4. retention: 600 partitions expire in one run, in one DROP PARTITION statement
UPDATE partman.part_config SET retention = '397 hour', retention_keep_table = 0, max_partitions_per_run = 1000 WHERE table_name = 'ev';
CALL tap.set_now('2026-02-11 13:30:00');
CALL partman.run_maintenance();
CALL tap.partition_count_is('t', 'ev', 401, '1001 - 600 partitions left');
CALL tap.query_is('SELECT PARTITION_NAME FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''
                      AND PARTITION_ORDINAL_POSITION = 1', 'p20260126_000000', 'oldest remaining partition');
CALL tap.hasnt_partition('t', 'ev', 'p20260125_230000', 'partition 600 (bound at the cut hour) dropped');
CALL tap.query_is('SELECT PARTITION_NAME FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''
                      AND PARTITION_ORDINAL_POSITION = 400', 'p20260211_150000', 'newest range partition kept');
CALL tap.partition_bound_is('t', 'ev', 'p20260126_000000', '''2026-01-26 01:00:00''', 'bound of the oldest remaining partition');
CALL tap.log_count_is('t.ev', 'retention', 'ok', 1, 'one DROP statement for all 600');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'no error rows after retention');
CALL tap.log_count_is(NULL, NULL, 'alert', 1, 'only the alert of the 8192 guard');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '3', 'rows of the dropped partitions are gone, the recent ones stay');
CALL tap.partition_rows_is('t', 'ev', 'p20260126_000000', 1, 'first second of the oldest remaining partition kept');
CALL tap.partition_rows_is('t', 'ev', 'p20260211_150000', 2, 'rows of the last partition kept');
CALL tap.query_is('SELECT COUNT(*) FROM (SELECT PARTITION_NAME AS n, PARTITION_DESCRIPTION AS d,
                         LAG(PARTITION_NAME) OVER (ORDER BY PARTITION_ORDINAL_POSITION) AS pn,
                         LAG(PARTITION_DESCRIPTION) OVER (ORDER BY PARTITION_ORDINAL_POSITION) AS pd
                    FROM information_schema.PARTITIONS
                   WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL) AS x
                  WHERE d <> ''MAXVALUE'' AND (pn >= n OR pd >= d)', '0', 'names and bounds still increase with the position');
CALL tap.query_is('SELECT COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''', '401', 'names still distinct');
CALL tap.hasnt_table('t', 'ev_p20260101_000000', 'no archive table with retention_keep_table = 0');

-- 5. a second run changes nothing
CALL partman.run_maintenance();
CALL tap.partition_count_is('t', 'ev', 401, 'second run: same partitions');
CALL tap.log_count_is('t.ev', 'retention', 'ok', 1, 'second run: no retention statement');
CALL tap.log_count_is('t.ev', 'premake', 'ok', 0, 'second run: no premake statement');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '3', 'second run: same rows');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'second run: no error rows');
CALL tap.log_count_is(NULL, NULL, 'alert', 1, 'second run: no new alert');

CALL tap.finish();
