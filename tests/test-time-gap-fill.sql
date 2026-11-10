-- partition_gap_fill on time tables: a partition that spans several intervals is split into
-- interval-sized pieces (REORGANIZE PARTITION); refused with an alert when it holds too many rows.
CALL tap.plan(35);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- pold [NULL, 11-01)  pwide [11-01, 11-05) = four days  then the grid
CREATE TABLE t.g (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS(created_at) (
    PARTITION pold VALUES LESS THAN ('2026-11-01 00:00:00'),
    PARTITION pwide VALUES LESS THAN ('2026-11-05 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.g', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.g (created_at) VALUES ('2026-10-20 00:00:00'), ('2026-11-02 00:00:00'), ('2026-11-04 23:00:00');
CALL tap.partitions_are('t', 'g', 'pold,pwide,p20261105,p20261106,p20261107,p20261108,p20261109,p20261110,p20261111,pmax',
                        'setup: a wide partition, then the grid');

-- dry run
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.g'', 1)', 'dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'one statement planned');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `t`.`g` REORGANIZE PARTITION `pwide` INTO (PARTITION `p20261101` VALUES LESS THAN (''2026-11-02 00:00:00''), PARTITION `p20261102` VALUES LESS THAN (''2026-11-03 00:00:00''), PARTITION `p20261103` VALUES LESS THAN (''2026-11-04 00:00:00''), PARTITION `p20261104` VALUES LESS THAN (''2026-11-05 00:00:00''))',
                  'the statement, pieces one interval wide');
CALL tap.query_is('SELECT CONCAT(action, '' '', message IS NULL) FROM partman.partman_result', 'gap_fill 1', 'action gap_fill, no message');
CALL tap.partition_count_is('t', 'g', 10, 'dry run changed nothing');
CALL tap.log_count_is('t.g', 'gap_fill', 'dry_run', 1, 'dry run logged');

-- for real
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.g'', 0)', 'split');
CALL tap.partitions_are('t', 'g', 'pold,p20261101,p20261102,p20261103,p20261104,p20261105,p20261106,p20261107,p20261108,p20261109,p20261110,p20261111,pmax',
                        'pwide replaced by four daily partitions; pold (no lower bound) kept');
CALL tap.partition_bound_is('t', 'g', 'p20261103', '''2026-11-04 00:00:00''', 'bound of a piece');
CALL tap.partition_bound_is('t', 'g', 'p20261104', '''2026-11-05 00:00:00''', 'last piece ends at the old bound');
CALL tap.partition_bound_is('t', 'g', 'pold', '''2026-11-01 00:00:00''', 'first partition untouched');
CALL tap.partition_rows_is('t', 'g', 'p20261102', 1, 'row on a lower bound goes to the partition that starts there');
CALL tap.partition_rows_is('t', 'g', 'p20261104', 1, 'row of the last day');
CALL tap.partition_rows_is('t', 'g', 'p20261101', 0, 'empty piece');
CALL tap.partition_rows_is('t', 'g', 'pold', 1, 'row of pold kept');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'real run also leaves the statement in partman_result');
CALL tap.log_count_is('t.g', 'gap_fill', 'ok', 1, 'logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''gap_fill'' AND run_id IS NULL', '2', 'outside maintenance runs');

CALL partman.partition_gap_fill('t.g', 0);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'second run: nothing to split');
CALL tap.log_count_is('t.g', 'gap_fill', 'ok', 1, 'nothing more logged');

-- refused: more rows than pmax_repair_max_rows
CREATE TABLE t.g2 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS(created_at) (
    PARTITION pold VALUES LESS THAN ('2026-11-01 00:00:00'),
    PARTITION pwide VALUES LESS THAN ('2026-11-05 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.g2', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.g2 (created_at) VALUES ('2026-11-02 00:00:00'), ('2026-11-03 00:00:00'), ('2026-11-04 00:00:00');
UPDATE partman.part_config SET pmax_repair_max_rows = 2 WHERE table_name = 'g2';
CALL partman.partition_gap_fill('t.g2', 0);
CALL tap.query_is('SELECT CONCAT(action, '' / '', statement IS NULL, '' / '', message) FROM partman.partman_result',
                  'gap_fill / 1 / partition pwide holds more than pmax_repair_max_rows (2) rows; not split', 'refusal in the result');
CALL tap.log_count_is('t.g2', 'gap_fill', 'alert', 1, 'alert logged');
CALL tap.has_partition('t', 'g2', 'pwide', 'partition left as it was');
UPDATE partman.part_config SET pmax_repair_max_rows = 3 WHERE table_name = 'g2';
CALL partman.partition_gap_fill('t.g2', 0);
CALL tap.hasnt_partition('t', 'g2', 'pwide', 'exactly the limit is split');

-- refused: more pieces than max_partitions_per_run
CREATE TABLE t.g3 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS(created_at) (
    PARTITION pold VALUES LESS THAN ('2026-10-01 00:00:00'),
    PARTITION pwide VALUES LESS THAN ('2026-10-11 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.g3', 'created_at', '1 day', '{"premake": 1}');
UPDATE partman.part_config SET max_partitions_per_run = 3 WHERE table_name = 'g3';
CALL partman.partition_gap_fill('t.g3', 0);
CALL tap.query_is('SELECT message FROM partman.partman_result',
                  'partition pwide needs 10 pieces, more than max_partitions_per_run (3); not split', 'too many pieces');
CALL tap.has_partition('t', 'g3', 'pwide', 'left as it was');

-- refused: a piece would take another partition's name
CREATE TABLE t.g4 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS(created_at) (
    PARTITION pold VALUES LESS THAN ('2026-11-01 00:00:00'),
    PARTITION pwide VALUES LESS THAN ('2026-11-04 00:00:00'),
    PARTITION p20261102 VALUES LESS THAN ('2026-11-05 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.g4', 'created_at', '1 day', '{"premake": 1}');
CALL partman.partition_gap_fill('t.g4', 0);
CALL tap.query_is('SELECT message FROM partman.partman_result',
                  'partition pwide not split: a piece would take the name of another partition', 'name collision');

-- a partition that is not a multiple of the interval (2 days): the last piece is shorter
CREATE TABLE t.g5 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS(created_at) (
    PARTITION pold VALUES LESS THAN ('2026-11-01 00:00:00'),
    PARTITION pwide VALUES LESS THAN ('2026-11-04 12:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.g5', 'created_at', '2 day', '{"premake": 1}');
CALL partman.partition_gap_fill('t.g5', 0);
CALL tap.partition_bound_is('t', 'g5', 'p20261103', '''2026-11-04 12:00:00''', 'last piece ends at the old bound, a day and a half long');
CALL tap.partition_bound_is('t', 'g5', 'p20261101', '''2026-11-03 00:00:00''', 'first piece named for its lower bound, two days wide');

-- the same shape with a 1 day interval: the grid after it already has a partition with the name of the last piece
CREATE TABLE t.g6 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS(created_at) (
    PARTITION pold VALUES LESS THAN ('2026-11-01 00:00:00'),
    PARTITION pwide VALUES LESS THAN ('2026-11-03 12:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.g6', 'created_at', '1 day', '{"premake": 1}');
CALL partman.partition_gap_fill('t.g6', 0);
CALL tap.query_is('SELECT message FROM partman.partman_result',
                  'partition pwide not split: a piece would take the name of another partition', 'name collision with the grid after it');

-- DATE column, monthly: three months in one partition
CREATE TABLE t.m (id BIGINT NOT NULL AUTO_INCREMENT, d DATE NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS(d) (
    PARTITION pold VALUES LESS THAN ('2026-09-01'),
    PARTITION pq VALUES LESS THAN ('2026-12-01'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.m', 'd', 'monthly', '{"premake": 1}');
CALL partman.partition_gap_fill('t.m', 0);
CALL tap.partitions_are('t', 'm', 'pold,p202609,p202610,p202611,p202612,pmax', 'monthly pieces');
CALL tap.partition_bound_is('t', 'm', 'p202610', '''2026-11-01''', 'DATE literal');

-- errors
CALL tap.throws_ok('CALL partman.partition_gap_fill(''t.nope'', 1)', '^partman: not managed: t.nope', 'unmanaged table refused');
CALL tap.throws_ok('CALL partman.partition_gap_fill(NULL, 1)', '^partman: not managed: NULL', 'NULL table refused');

CALL tap.finish();
