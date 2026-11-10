-- partition_gap_fill on id tables: a partition that spans several intervals is split into
-- interval-sized pieces on the id grid; refused with an alert when it holds too many rows.
CALL tap.plan(28);
SET @partman_quiet = 1;

-- pold [NULL,1000)  pwide [1000,5000) = four intervals  then the grid
CREATE TABLE t.i (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS(id) (
    PARTITION pold VALUES LESS THAN (1000),
    PARTITION pwide VALUES LESS THAN (5000),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.i', 'id', '1000', '{"premake": 1}');
INSERT INTO t.i (id) VALUES (10), (1000), (2999), (4999);
CALL tap.partitions_are('t', 'i', 'pold,pwide,pmax', 'setup: a wide partition below pmax (an empty table: no partitions made ahead)');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.i'', 1)', 'dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'one statement planned');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `t`.`i` REORGANIZE PARTITION `pwide` INTO (PARTITION `p1000` VALUES LESS THAN (2000), PARTITION `p2000` VALUES LESS THAN (3000), PARTITION `p3000` VALUES LESS THAN (4000), PARTITION `p4000` VALUES LESS THAN (5000))',
                  'the statement, pieces one interval wide');
CALL tap.partition_count_is('t', 'i', 3, 'dry run changed nothing');
CALL tap.log_count_is('t.i', 'gap_fill', 'dry_run', 1, 'dry run logged');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.i'', 0)', 'split');
CALL tap.partitions_are('t', 'i', 'pold,p1000,p2000,p3000,p4000,pmax', 'pwide replaced by four pieces; pold kept');
CALL tap.partition_bound_is('t', 'i', 'p1000', '2000', 'first piece');
CALL tap.partition_bound_is('t', 'i', 'p4000', '5000', 'last piece ends at the old bound');
CALL tap.partition_bound_is('t', 'i', 'pold', '1000', 'first partition untouched');
CALL tap.partition_rows_is('t', 'i', 'p1000', 1, 'row on a lower bound goes to the partition that starts there');
CALL tap.partition_rows_is('t', 'i', 'p2000', 1, 'row 2999');
CALL tap.partition_rows_is('t', 'i', 'p3000', 0, 'empty piece');
CALL tap.partition_rows_is('t', 'i', 'p4000', 1, 'row 4999');
CALL tap.partition_rows_is('t', 'i', 'pold', 1, 'row of pold kept');
CALL tap.log_count_is('t.i', 'gap_fill', 'ok', 1, 'logged');

CALL partman.partition_gap_fill('t.i', 0);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'second run: nothing to split');

-- a partition that is not a multiple of the interval: the last piece is shorter
CREATE TABLE t.i2 (id BIGINT NOT NULL, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS(id) (
    PARTITION pold VALUES LESS THAN (1000),
    PARTITION pwide VALUES LESS THAN (4500),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.i2', 'id', '1000', '{"premake": 1}');
CALL partman.partition_gap_fill('t.i2', 0);
CALL tap.partitions_are('t', 'i2', 'pold,p1000,p2000,p3000,p4000,pmax', 'pieces 1000..2000..3000..4000..4500');
CALL tap.partition_bound_is('t', 'i2', 'p4000', '4500', 'short last piece');

-- offset: the pieces follow the grid of the table, which starts at the offset
CREATE TABLE t.i3 (id BIGINT NOT NULL, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS(id) (
    PARTITION pold VALUES LESS THAN (1001),
    PARTITION pwide VALUES LESS THAN (4001),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.i3', 'id', '1000', '{"premake": 1, "offset_id": 1}');
CALL partman.partition_gap_fill('t.i3', 0);
CALL tap.partitions_are('t', 'i3', 'pold,p1001,p2001,p3001,pmax', 'pieces on the offset grid');

-- refused: more rows than pmax_repair_max_rows
CREATE TABLE t.i4 (id BIGINT NOT NULL, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS(id) (
    PARTITION pold VALUES LESS THAN (1000),
    PARTITION pwide VALUES LESS THAN (5000),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.i4', 'id', '1000', '{"premake": 1}');
INSERT INTO t.i4 (id) VALUES (1500), (2500), (3500);
UPDATE partman.part_config SET pmax_repair_max_rows = 2 WHERE table_name = 'i4';
CALL partman.partition_gap_fill('t.i4', 0);
CALL tap.query_is('SELECT CONCAT(action, '' / '', statement IS NULL, '' / '', message) FROM partman.partman_result',
                  'gap_fill / 1 / partition pwide holds more than pmax_repair_max_rows (2) rows; not split', 'refusal in the result');
CALL tap.log_count_is('t.i4', 'gap_fill', 'alert', 1, 'alert logged');
CALL tap.has_partition('t', 'i4', 'pwide', 'partition left as it was');
UPDATE partman.part_config SET pmax_repair_max_rows = 3 WHERE table_name = 'i4';
CALL partman.partition_gap_fill('t.i4', 0);
CALL tap.hasnt_partition('t', 'i4', 'pwide', 'exactly the limit is split');

-- refused: more pieces than max_partitions_per_run
CREATE TABLE t.i5 (id BIGINT NOT NULL, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS(id) (
    PARTITION pold VALUES LESS THAN (1000),
    PARTITION pwide VALUES LESS THAN (11000),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.i5', 'id', '1000', '{"premake": 1}');
UPDATE partman.part_config SET max_partitions_per_run = 3 WHERE table_name = 'i5';
CALL partman.partition_gap_fill('t.i5', 0);
CALL tap.query_is('SELECT message FROM partman.partman_result',
                  'partition pwide needs 10 pieces, more than max_partitions_per_run (3); not split', 'too many pieces');

-- refused: a piece would take another partition's name
CREATE TABLE t.i6 (id BIGINT NOT NULL, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS(id) (
    PARTITION pold VALUES LESS THAN (1000),
    PARTITION pwide VALUES LESS THAN (3000),
    PARTITION p2000 VALUES LESS THAN (3500),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.i6', 'id', '1000', '{"premake": 1}');
CALL partman.partition_gap_fill('t.i6', 0);
CALL tap.query_is('SELECT message FROM partman.partman_result',
                  'partition pwide not split: a piece would take the name of another partition', 'name collision');

CALL tap.throws_ok('CALL partman.partition_gap_fill(''t.nope'', 0)', '^partman: not managed: t.nope', 'unmanaged table refused');

CALL tap.finish();
