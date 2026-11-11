-- Partition lists longer than 64 KB in the two paths that are not maintenance premake: create_partition_time
-- (one REORGANIZE with about 1200 partition definitions, about 90 KB) and retention (one DROP PARTITION whose
-- internal list of 2253 hex names is about 74 KB). Both lists were once held in 64 KB variables.
--
-- Fixed clock arithmetic, hourly table, premake 2. create_parent at 2026-01-01 00:30:00: three partitions, upper
-- bound 03:00. Partition number i (1-based) has upper bound 2026-01-01 00:00 + i hours.
-- create_partition_time until 2026-02-20 00:00:00 (1200 hours after 2026-01-01 00:00): the partition of that hour,
-- p20260220_000000, is number 1201.
-- Maintenance at 2026-04-05 00:30:00 (94 days = 2256 hours): target 03:00, so 2259 partitions and pmax.
-- Retention of 3 hours at that clock: cut 2026-04-04 21:30:00; upper bounds at or below it are numbers 1..2253
-- (number 2253 ends 2026-04-04 21:00:00). 2260 - 2253 = 7 left, the oldest is p20260404_210000.
CALL tap.plan(16);
CALL tap.set_now('2026-01-01 00:30:00');
SET @partman_quiet = 1;

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.ev'', ''created_at'', ''time'', ''1 hour'', 2)', 'create_parent');
UPDATE partman.part_config SET max_partitions_per_run = 3000 WHERE table_name = 'ev';

-- 1. create_partition_time: about 1200 definitions in one statement
CALL tap.lives_ok('CALL partman.create_partition_time(''t.ev'', ''2026-02-20 00:00:00'')', 'create_partition_time over 1200 hours');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''
                      AND PARTITION_NAME = ''p20260220_000000''', '1', 'the partition of the requested hour exists');
CALL tap.query_is('SELECT COUNT(*) >= 1202 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''',
                  '1', 'at least 1201 range partitions and pmax');
CALL tap.query_is('SELECT PARTITION_NAME FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''
                    ORDER BY PARTITION_ORDINAL_POSITION DESC LIMIT 1', 'pmax', 'pmax stays last');
CALL tap.log_count_is('t.ev', 'create_partition', 'ok', 1, 'one statement for the whole gap');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'no error rows');

-- 2. maintenance fills up to the clock: 2259 partitions and pmax
CALL tap.set_now('2026-04-05 00:30:00');
CALL partman.run_maintenance();
CALL tap.partition_count_is('t', 'ev', 2260, '2259 hourly partitions and pmax');
INSERT INTO t.ev (created_at) VALUES ('2026-01-01 00:10:00'), ('2026-04-04 20:59:59'), ('2026-04-04 21:00:00'), ('2026-04-05 00:10:00');

-- 3. retention: 2253 partitions expire in one run
UPDATE partman.part_config SET retention = '3 hour', retention_keep_table = 0 WHERE table_name = 'ev';
CALL partman.run_maintenance();
CALL tap.partition_count_is('t', 'ev', 7, '2253 dropped, 6 range partitions and pmax left');
CALL tap.query_is('SELECT PARTITION_NAME FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''
                      AND PARTITION_ORDINAL_POSITION = 1', 'p20260404_210000', 'oldest remaining partition');
CALL tap.log_count_is('t.ev', 'retention', 'ok', 1, 'one DROP statement for all of them');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'no error rows after retention');
CALL tap.log_count_is(NULL, NULL, 'alert', 0, 'no alert rows');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '2', 'rows of the expired partitions are gone, the recent ones stay');
CALL tap.query_is('SELECT MAX(CHAR_LENGTH(statement)) <= 16004 FROM partman.part_log', '1', 'logged statements are cut at 16000 characters');

-- 4. a second run changes nothing
CALL partman.run_maintenance();
CALL tap.partition_count_is('t', 'ev', 7, 'second run: same layout');
CALL tap.finish();
