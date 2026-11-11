-- partition_gap_fill and show_partition_name on a TIMESTAMP table in a zone with daylight saving (Europe/Berlin).
-- On 2026-03-29 the local clock jumps from 02:00 CET to 03:00 CEST: the local hour 02:00 .. 02:59 does not exist.
-- MySQL maps a nonexistent local time to the instant of 03:00 CEST, so UNIX_TIMESTAMP('2026-03-29 02:00:00') and
-- UNIX_TIMESTAMP('2026-03-29 03:00:00') are the same number, 1774746000 (2026-03-29 01:00:00 UTC). A step whose two ends
-- give the same bound is zero-width and gets no partition. test-tz-dst-edges.sql covers create_parent and maintenance;
-- here:
--   * partition_gap_fill splits a wide hand-made partition over the gap without a partition for the skipped hour,
--     leaves a partition that spans one real hour and the skipped one (01:00 .. 03:00 local) as it is, and is idempotent
--   * show_partition_name never names the skipped hour, for existing partitions and for partitions still to be created
--   * rows at 01:59:59 and 03:00:00 local land in the partitions on either side of the gap after the split
-- Without the time zone tables CONVERT_TZ to Europe/Berlin is NULL, the statements run in '+00:00' and every assertion
-- of the file is reported as SKIP.
--
-- Epoch arithmetic used below (UTC, seconds):
--   2026-03-29 00:00:00 UTC = 20541 days * 86400 = 1774742400   (20541 = 56 * 365 + 14 leap days to 2026-01-01 = 20454,
--                                                               + 31 + 28 + 28 = 87 days to 03-29)
--   before 02:00 local the offset is +01:00 (CET), from 03:00 local it is +02:00 (CEST):
--   local 03-28 23:00 CET = 03-28 22:00 UTC = 1774742400 - 7200 = 1774735200
--   local 03-29 00:00 CET = 03-28 23:00 UTC = 1774742400 - 3600 = 1774738800
--   local 03-29 01:00 CET = 03-29 00:00 UTC = 1774742400
--   local 03-29 02:00 (nonexistent) and 03:00 CEST = 03-29 01:00 UTC = 1774746000
--   local 03-29 04:00 CEST = 02:00 UTC = 1774749600
--   local 03-29 05:00 CEST = 03:00 UTC = 1774753200
--   local 03-29 06:00 CEST = 04:00 UTC = 1774756800
--   local 03-29 07:00 CEST = 05:00 UTC = 1774760400
CALL tap.plan(53);
SET SESSION time_zone = '+00:00';
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

SET @tz_ok = (CONVERT_TZ('2026-01-01 00:00:00', '+00:00', 'Europe/Berlin') IS NOT NULL);
SET @z = IF(@tz_ok, 'Europe/Berlin', '+00:00');
SET @tap_skip_n = IF(@tz_ok, 0, 53), @tap_skip_reason = 'time zone tables not loaded';

-- queries shared by several tables; #T# is the table name
SET @q_inc = 'SELECT COUNT(*) FROM information_schema.PARTITIONS a JOIN information_schema.PARTITIONS b
  ON b.TABLE_SCHEMA = a.TABLE_SCHEMA AND b.TABLE_NAME = a.TABLE_NAME AND b.PARTITION_ORDINAL_POSITION = a.PARTITION_ORDINAL_POSITION + 1
  WHERE a.TABLE_SCHEMA = ''t'' AND a.TABLE_NAME = ''#T#'' AND b.PARTITION_DESCRIPTION <> ''MAXVALUE''
    AND CAST(b.PARTITION_DESCRIPTION AS UNSIGNED) <= CAST(a.PARTITION_DESCRIPTION AS UNSIGNED)';
SET @q_distinct = 'SELECT COUNT(*) = COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''#T#''';
SET @q_bounds = 'SELECT GROUP_CONCAT(PARTITION_NAME, ''='', PARTITION_DESCRIPTION ORDER BY PARTITION_ORDINAL_POSITION)
  FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''#T#''';

-- "now" is 2026-03-28 20:00:00 UTC = 21:00 CET. With premake 1 adoption has nothing to add: the last hand-made bound
-- of every table below (01:00 local on 03-29 or later) is past the target 23:00 CET.
CALL tap.set_now('2026-03-28 20:00:00');

-- ---- a. a wide partition over the gap: split, no partition for the skipped hour -------------------------------------
-- 00:00 .. 06:00 local on 03-29 is one partition, between hourly neighbours.
--   pold                < 1774735200   (03-28 23:00 CET)
--   p20260328_230000    < 1774738800   (03-29 00:00 CET)
--   pwide               < 1774756800   (03-29 06:00 CEST)
--   p20260329_060000    < 1774760400   (03-29 07:00 CEST)
--   pmax
CALL tap._exec(CONCAT('SET SESSION time_zone = ', QUOTE(@z)));
CREATE TABLE t.gf (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE (UNIX_TIMESTAMP(created_at)) (
    PARTITION pold VALUES LESS THAN (1774735200),
    PARTITION p20260328_230000 VALUES LESS THAN (1774738800),
    PARTITION pwide VALUES LESS THAN (1774756800),
    PARTITION p20260329_060000 VALUES LESS THAN (1774760400),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''t.gf'', ''created_at'', ''1 hour'', ''{"premake": 1}'')', 'gap fill: adopt the hand-made table');
CALL tap.partitions_are('t', 'gf', 'pold,p20260328_230000,pwide,p20260329_060000,pmax', 'gap fill: setup, one wide partition');
CALL tap.query_is(REPLACE(@q_bounds, '#T#', 'gf'),
                  'pold=1774735200,p20260328_230000=1774738800,pwide=1774756800,p20260329_060000=1774760400,pmax=MAXVALUE',
                  'gap fill: setup bounds');
-- rows go in before the split, in the session zone Berlin (still the session zone here):
--   01:59:59 CET = 00:59:59 UTC = 1774742400 + 3599 = 1774745999, below 1774746000
--   03:00:00 CEST = 01:00:00 UTC = 1774746000, the bound itself, so it belongs to the next partition
INSERT INTO t.gf (created_at) VALUES ('2026-03-29 01:59:59'), ('2026-03-29 03:00:00');
SET SESSION time_zone = '+00:00';

-- dry run, called from a UTC session: the zone of the table is used
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.gf'', 1)', 'gap fill: dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'gap fill: one statement planned');
-- pieces of pwide: lower 00:00 local, upper 06:00 local, k = _time_steps(00:00, 05:59:59, 1 hour) + 1 = 5 + 1 = 6 steps
--   00:00 -> 01:00  bounds 1774738800 and 1774742400, differ: p20260329_000000 LESS THAN (1774742400)
--   01:00 -> 02:00  bounds 1774742400 and 1774746000, differ: p20260329_010000 LESS THAN (1774746000)
--   02:00 -> 03:00  bounds 1774746000 and 1774746000, equal: left out
--   03:00 -> 04:00  bounds 1774746000 and 1774749600: p20260329_030000 LESS THAN (1774749600)
--   04:00 -> 05:00  p20260329_040000 LESS THAN (1774753200)
--   05:00 -> 06:00  p20260329_050000 LESS THAN (1774756800), the old upper bound
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `t`.`gf` REORGANIZE PARTITION `pwide` INTO (PARTITION `p20260329_000000` VALUES LESS THAN (1774742400), PARTITION `p20260329_010000` VALUES LESS THAN (1774746000), PARTITION `p20260329_030000` VALUES LESS THAN (1774749600), PARTITION `p20260329_040000` VALUES LESS THAN (1774753200), PARTITION `p20260329_050000` VALUES LESS THAN (1774756800))',
                  'gap fill: the statement has five pieces and none for 02:00');
CALL tap.query_is('SELECT CONCAT(action, '' '', message IS NULL) FROM partman.partman_result', 'gap_fill 1', 'gap fill: action gap_fill, no message');
CALL tap.partition_count_is('t', 'gf', 5, 'gap fill: the dry run changed nothing');
CALL tap.log_count_is('t.gf', 'gap_fill', 'dry_run', 1, 'gap fill: dry run logged');

-- for real
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.gf'', 0)', 'gap fill: split');
-- 5 old partitions - pwide + 5 pieces = 9
CALL tap.partitions_are('t', 'gf',
                        'pold,p20260328_230000,p20260329_000000,p20260329_010000,p20260329_030000,p20260329_040000,p20260329_050000,p20260329_060000,pmax',
                        'gap fill: hourly partitions, none for the skipped hour');
CALL tap.hasnt_partition('t', 'gf', 'p20260329_020000', 'gap fill: no partition for 02:00');
CALL tap.hasnt_partition('t', 'gf', 'pwide', 'gap fill: the wide partition is gone');
-- each partition ends where the next one starts: the bounds below are the upper edges in order
CALL tap.query_is(REPLACE(@q_bounds, '#T#', 'gf'),
                  'pold=1774735200,p20260328_230000=1774738800,p20260329_000000=1774742400,p20260329_010000=1774746000,p20260329_030000=1774749600,p20260329_040000=1774753200,p20260329_050000=1774756800,p20260329_060000=1774760400,pmax=MAXVALUE',
                  'gap fill: exact bounds, no hole');
CALL tap.query_is(REPLACE(@q_inc, '#T#', 'gf'), '0', 'gap fill: bounds strictly increasing');
CALL tap.query_is(REPLACE(@q_distinct, '#T#', 'gf'), '1', 'gap fill: no duplicate partition names');
CALL tap.partition_bound_is('t', 'gf', 'p20260329_000000', '1774742400', 'gap fill: 00:00 piece ends at 01:00 CET');
CALL tap.partition_bound_is('t', 'gf', 'p20260329_010000', '1774746000', 'gap fill: 01:00 piece ends at 03:00 CEST, the instant of the skipped 02:00');
CALL tap.partition_bound_is('t', 'gf', 'p20260329_030000', '1774749600', 'gap fill: 03:00 piece ends at 04:00 CEST');
CALL tap.partition_bound_is('t', 'gf', 'p20260329_050000', '1774756800', 'gap fill: last piece ends at the old bound, 06:00 CEST');
CALL tap.log_count_is('t.gf', 'gap_fill', 'ok', 1, 'gap fill: logged once');
CALL tap.query_is('SELECT @@SESSION.time_zone', '+00:00', 'gap fill: session zone restored');
-- rows
CALL tap.partition_rows_is('t', 'gf', 'p20260329_010000', 1, 'rows: 01:59:59 local is in the partition before the gap');
CALL tap.partition_rows_is('t', 'gf', 'p20260329_030000', 1, 'rows: 03:00:00 local is in the partition after the gap');
CALL tap.query_is('SELECT COUNT(*) FROM t.gf', '2', 'rows: none lost by the split');

-- second run: nothing left to split
CALL partman.partition_gap_fill('t.gf', 0);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'gap fill: second run has nothing to do');
CALL tap.log_count_is('t.gf', 'gap_fill', 'ok', 1, 'gap fill: second run logged nothing more');
CALL tap.partition_count_is('t', 'gf', 9, 'gap fill: second run changed nothing');

-- ---- b. a partition that spans one real hour and the skipped one: not split into itself --------------------------------
-- p20260329_010000 holds 01:00 CET .. 03:00 CEST local, which is one hour of clock time (00:00 .. 01:00 UTC).
--   pold                < 1774738800   (03-29 00:00 CET)
--   p20260329_000000    < 1774742400   (01:00 CET)
--   p20260329_010000    < 1774746000   (03:00 CEST): lower 01:00, upper 03:00 local, two wall-clock hours, one real hour
--   p20260329_030000    < 1774749600   (04:00 CEST)
--   pmax
-- For p20260329_010000: lower + 1 hour = 02:00 local < 03:00, so the first test does not skip it, but
-- bound(02:00) = 1774746000 = bound(03:00): the first piece would end at the bound of the partition, the rest is
-- zero-width, so there is nothing to split. The other partitions are one interval wide.
CALL tap._exec(CONCAT('SET SESSION time_zone = ', QUOTE(@z)));
CREATE TABLE t.gk (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE (UNIX_TIMESTAMP(created_at)) (
    PARTITION pold VALUES LESS THAN (1774738800),
    PARTITION p20260329_000000 VALUES LESS THAN (1774742400),
    PARTITION p20260329_010000 VALUES LESS THAN (1774746000),
    PARTITION p20260329_030000 VALUES LESS THAN (1774749600),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''t.gk'', ''created_at'', ''1 hour'', ''{"premake": 1}'')', 'one real hour: adopt the hand-made table');
CALL tap.partitions_are('t', 'gk', 'pold,p20260329_000000,p20260329_010000,p20260329_030000,pmax', 'one real hour: setup');
SET SESSION time_zone = '+00:00';
CALL partman.partition_gap_fill('t.gk', 1);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'one real hour: dry run plans no statement');
CALL partman.partition_gap_fill('t.gk', 0);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'one real hour: real run runs no statement');
CALL tap.partitions_are('t', 'gk', 'pold,p20260329_000000,p20260329_010000,p20260329_030000,pmax', 'one real hour: partitions unchanged');
CALL tap.partition_bound_is('t', 'gk', 'p20260329_010000', '1774746000', 'one real hour: bound unchanged');
CALL tap.log_count_is('t.gk', 'gap_fill', 'ok', 0, 'one real hour: nothing logged as gap_fill ok');
CALL tap.log_count_is('t.gk', 'gap_fill', NULL, 0, 'one real hour: nothing logged as gap_fill at all');

-- ---- c. show_partition_name around the gap ---------------------------------------------------------------------------
-- The value is local time of the zone of the table, whatever the session zone (here +00:00).
-- Existing partitions of t.gf (after the split): a value is matched with lower_t <= value < upper_t, where the bounds
-- are converted back to local time: p20260329_010000 is [01:00, 03:00) local (upper 1774746000 = 03:00 CEST).
CALL partman.show_partition_name('t.gf', '2026-03-29 00:00:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists) FROM partman.partman_result', 'p20260329_000000/1', 'name: 00:00:00 is the first second of its partition');
CALL partman.show_partition_name('t.gf', '2026-03-29 01:59:59');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists) FROM partman.partman_result', 'p20260329_010000/1', 'name: 01:59:59 is before the gap');
-- A local time in the gap does not exist: the server stores it at the instant of 03:00 CEST (1774746000), so the row
-- is in p20260329_030000 [03:00, 04:00) local (upper 1774749600 = 04:00 CEST) and that is the answer. 02:00:00 and
-- 02:59:59 are the two ends of the gap, 02:30:00 the middle; all three give UNIX_TIMESTAMP = 1774746000.
CALL partman.show_partition_name('t.gf', '2026-03-29 02:00:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists) FROM partman.partman_result', 'p20260329_030000/1', 'name: 02:00:00, the first second of the gap, is in the partition after it');
CALL partman.show_partition_name('t.gf', '2026-03-29 02:30:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists, ''/'', lower_bound, ''/'', upper_bound) FROM partman.partman_result',
                  'p20260329_030000/1/2026-03-29 03:00:00/2026-03-29 04:00:00', 'name: a value in the gap is in the partition the server stores it in, p20260329_030000');
CALL partman.show_partition_name('t.gf', '2026-03-29 02:59:59');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists) FROM partman.partman_result', 'p20260329_030000/1', 'name: 02:59:59, the last second of the gap, is in the partition after it');
CALL partman.show_partition_name('t.gf', '2026-03-29 03:00:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists) FROM partman.partman_result', 'p20260329_030000/1', 'name: 03:00:00 is the first second after the gap');
CALL partman.show_partition_name('t.gf', '2026-03-29 06:30:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists) FROM partman.partman_result', 'p20260329_060000/1', 'name: 06:30:00 is in the last hand-made hour');
-- past the last bound (07:00 local = 1774760400): k = _time_steps(07:00, 07:30, 1 hour) = 0, step 07:00 .. 08:00
CALL partman.show_partition_name('t.gf', '2026-03-29 07:30:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists) FROM partman.partman_result', 'p20260329_070000/0', 'name: past the last bound the next hour on the grid');
CALL tap.query_is('SELECT @@SESSION.time_zone', '+00:00', 'name: session zone restored');

-- A table whose last bound is 01:00 local (1774742400), so the gap is still to be created:
--   p20260329_000000 < 1774742400, pmax
CALL tap._exec(CONCAT('SET SESSION time_zone = ', QUOTE(@z)));
CREATE TABLE t.gp (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE (UNIX_TIMESTAMP(created_at)) (
    PARTITION p20260329_000000 VALUES LESS THAN (1774742400),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''t.gp'', ''created_at'', ''1 hour'', ''{"premake": 1}'')', 'name, to be created: adopt the hand-made table');
CALL tap.partitions_are('t', 'gp', 'p20260329_000000,pmax', 'name, to be created: setup');
SET SESSION time_zone = '+00:00';
-- 01:30: k = _time_steps(01:00, 01:30, 1 hour) = 0, step 01:00 .. 02:00, bounds 1774742400 and 1774746000 differ
CALL partman.show_partition_name('t.gp', '2026-03-29 01:30:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists, ''/'', lower_bound, ''/'', upper_bound) FROM partman.partman_result',
                  'p20260329_010000/0/2026-03-29 01:00:00/2026-03-29 02:00:00', 'name, to be created: 01:30:00 is in the hour before the gap');
-- 02:00: k = 1, step 02:00 .. 03:00 has bounds 1774746000 and 1774746000: skipped, k = 2, step 03:00 .. 04:00
CALL partman.show_partition_name('t.gp', '2026-03-29 02:00:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists, ''/'', lower_bound, ''/'', upper_bound) FROM partman.partman_result',
                  'p20260329_030000/0/2026-03-29 03:00:00/2026-03-29 04:00:00', 'name, to be created: 02:00:00 goes to the 03:00 partition');
-- 02:30: k = _time_steps(01:00, 02:30, 1 hour) = 1, the same step, skipped, k = 2
CALL partman.show_partition_name('t.gp', '2026-03-29 02:30:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists, ''/'', lower_bound, ''/'', upper_bound) FROM partman.partman_result',
                  'p20260329_030000/0/2026-03-29 03:00:00/2026-03-29 04:00:00', 'name, to be created: a value in the gap is never named p20260329_020000');
-- 03:00: k = 2, step 03:00 .. 04:00
CALL partman.show_partition_name('t.gp', '2026-03-29 03:00:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists, ''/'', lower_bound, ''/'', upper_bound) FROM partman.partman_result',
                  'p20260329_030000/0/2026-03-29 03:00:00/2026-03-29 04:00:00', 'name, to be created: 03:00:00 is the first second after the gap');

-- ---- d. show_partition_name in the repeated hour of autumn --------------------------------------------------------------
-- 2026-10-25 03:00 CEST becomes 02:00 CET: the local hour 02:00 .. 02:59 happens twice. 2026-10-25 00:00 UTC =
-- 1774742400 + 210 days * 86400 = 1792886400 (210 = 3 days to 04-01 + 30 + 31 + 30 + 31 + 31 + 30 = 183 + 24 days to 10-25).
--   pold                  < 1792882800   (01:00 CEST = 10-24 23:00 UTC)
--   p20261025_010000      < 1792886400   (02:00 CEST = 00:00 UTC)
--   p20261025_020000      < 1792890000   (first 02:00 .. 02:59, CEST: 00:00 .. 01:00 UTC)
--   pcet                  < 1792893600   (second 02:00 .. 02:59, CET: 01:00 .. 02:00 UTC)
--   p20261025_030000      < 1792897200   (03:00 CET = 02:00 UTC)
-- A row inserted with the literal '2026-10-25 02:30:00' is stored at the first instant, 00:30 UTC = 1792888200, which is
-- in p20261025_020000. That partition starts at 02:00 CEST and ends at 02:00 CET, so both bounds read 02:00:00 local.
CALL tap._exec(CONCAT('SET SESSION time_zone = ', QUOTE(@z)));
CREATE TABLE t.ga (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE (UNIX_TIMESTAMP(created_at)) (
    PARTITION pold VALUES LESS THAN (1792882800),
    PARTITION p20261025_010000 VALUES LESS THAN (1792886400),
    PARTITION p20261025_020000 VALUES LESS THAN (1792890000),
    PARTITION pcet VALUES LESS THAN (1792893600),
    PARTITION p20261025_030000 VALUES LESS THAN (1792897200),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''t.ga'', ''created_at'', ''1 hour'', ''{"premake": 1}'')', 'name, autumn: adopt the hand-made table');
SET SESSION time_zone = '+00:00';
CALL partman.show_partition_name('t.ga', '2026-10-25 02:30:00');
CALL tap.query_is('SELECT CONCAT(partition_name, ''/'', partition_exists, ''/'', lower_bound, ''/'', upper_bound) FROM partman.partman_result',
                  'p20261025_020000/1/2026-10-25 02:00:00/2026-10-25 02:00:00', 'name, autumn: 02:30:00 of the repeated hour is in the partition of its first instant');
SET @tap_skip_n = 0;

SET SESSION time_zone = SYSTEM;
CALL tap.finish();
