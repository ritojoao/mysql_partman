-- partition_data_proc option order: ASC (default) and DESC move different rows in the first batches; the stored
-- position and the resume work in both orders; a composite key; delete_source; refusals
CALL tap.plan(43);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- source: 12 rows, id n is on day 2026-11-n
CREATE TABLE t.src (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src VALUES
  (1, '2026-11-01 06:00:00', 10), (2, '2026-11-02 06:00:00', 20), (3, '2026-11-03 06:00:00', 30),
  (4, '2026-11-04 06:00:00', 40), (5, '2026-11-05 06:00:00', 50), (6, '2026-11-06 06:00:00', 60),
  (7, '2026-11-07 06:00:00', 70), (8, '2026-11-08 06:00:00', 80), (9, '2026-11-09 06:00:00', 90),
  (10, '2026-11-10 06:00:00', 100), (11, '2026-11-11 06:00:00', 110), (12, '2026-11-12 06:00:00', 120);

CREATE TABLE t.d_desc (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.d_asc (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.d_del (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.d_bad (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.d_desc', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-11-01"}');
CALL partman.create_partition('t.d_asc', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-11-01"}');
CALL partman.create_partition('t.d_del', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-11-01"}');
CALL partman.create_partition('t.d_bad', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-11-01"}');

-- DESC: two batches of 3 move the three highest keys twice
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d_desc'', ''t.src'', ''{"batch_size": 3, "batches": 2, "order": "DESC"}'')', 'DESC, stopped after 2 batches');
CALL tap.query_is('SELECT COUNT(*) FROM t.d_desc', '6', 'DESC: six rows moved');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.d_desc', '7,8,9,10,11,12', 'DESC: the newest six rows');
CALL tap.query_is('SELECT JSON_EXTRACT(partition_data_position, ''$.key'') FROM partman.part_config WHERE table_name = ''d_desc''', '["7"]', 'DESC: position is the last key moved');
CALL tap.query_is('SELECT JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.order'')) FROM partman.part_config WHERE table_name = ''d_desc''', 'DESC', 'DESC: order stored in the position');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''d_desc''', '1', 'DESC: marker stays after a stop by batches');
CALL tap.partition_rows_is('t', 'd_desc', 'p20261112', 1, 'DESC: the first batch created the partition of the newest row');
CALL tap.partition_rows_is('t', 'd_desc', 'p20261101', 0, 'DESC: the oldest day is still empty');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d_desc'', ''t.src'', ''{"batch_size": 3}'')',
  '^partman: an unfinished run pages in DESC order; run it again with option order DESC$', 'resume in the other order refused');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d_desc'', ''t.src'', ''{"batch_size": 3, "order": "desc"}'')', 'resume DESC (lower case accepted)');
CALL tap.query_is('SELECT COUNT(*) FROM t.d_desc', '12', 'DESC: all rows after the resume');
CALL tap.query_is('SELECT SUM(id) FROM t.d_desc', '78', 'DESC: every row exactly once');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, ''/'', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''d_desc''', '0/1', 'DESC: marker and position cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''d_desc'' AND message = ''resumed after 6 rows''', '1', 'DESC: resume logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''d_desc'' AND message LIKE ''started: copy from t.src in descending key order%''', '1', 'DESC: start logged with the order');
CALL tap.partition_rows_is('t', 'd_desc', 'pmax', 0, 'DESC: nothing in pmax');
CALL tap.partition_rows_is('t', 'd_desc', 'p20261101', 1, 'DESC: the oldest row arrived last');

-- ASC: the same two batches move the three lowest keys twice
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d_asc'', ''t.src'', ''{"batch_size": 3, "batches": 2}'')', 'ASC (default), stopped after 2 batches');
CALL tap.query_is('SELECT COUNT(*) FROM t.d_asc', '6', 'ASC: six rows moved');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.d_asc', '1,2,3,4,5,6', 'ASC: the oldest six rows');
CALL tap.query_is('SELECT JSON_EXTRACT(partition_data_position, ''$.key'') FROM partman.part_config WHERE table_name = ''d_asc''', '["6"]', 'ASC: position is the last key moved');
CALL tap.query_is('SELECT JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.order'')) FROM partman.part_config WHERE table_name = ''d_asc''', 'ASC', 'ASC: order stored in the position');
CALL tap.hasnt_partition('t', 'd_asc', 'p20261112', 'ASC: no partition for the newest row yet');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d_asc'', ''t.src'', ''{"batch_size": 3, "order": "DESC"}'')',
  '^partman: an unfinished run pages in ASC order; run it again with option order ASC$', 'ASC run resumed as DESC refused');
-- a position written before the option existed has no order key: it is ASC
UPDATE partman.part_config SET partition_data_position = JSON_REMOVE(partition_data_position, '$.order') WHERE table_name = 'd_asc';
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d_asc'', ''t.src'', ''{"batch_size": 3, "order": "DESC"}'')',
  '^partman: an unfinished run pages in ASC order', 'old position without order counts as ASC');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d_asc'', ''t.src'', ''{"batch_size": 3}'')', 'resume ASC from the old position');
CALL tap.query_is('SELECT COUNT(*) FROM t.d_asc', '12', 'ASC: all rows after the resume');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, ''/'', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''d_asc''', '0/1', 'ASC: marker and position cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''d_asc'' AND message = ''started: copy from t.src''', '1', 'ASC: start logged without an order');

-- composite key, DESC: (id, grp) compared as a row
CREATE TABLE t.src2 (id INT NOT NULL, grp INT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, grp));
INSERT INTO t.src2 VALUES (1, 1, '2026-11-01 06:00:00'), (1, 2, '2026-11-02 06:00:00'), (2, 1, '2026-11-03 06:00:00'),
                          (2, 2, '2026-11-04 06:00:00'), (3, 1, '2026-11-05 06:00:00');
CREATE TABLE t.d_cmp (id INT NOT NULL, grp INT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, grp, created_at));
CALL partman.create_partition('t.d_cmp', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-11-01"}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d_cmp'', ''t.src2'', ''{"batch_size": 2, "batches": 1, "order": "DESC"}'')', 'composite key, DESC, one batch');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(id, ''-'', grp) ORDER BY id, grp) FROM t.d_cmp', '2-2,3-1', 'composite DESC: the two highest keys');
CALL tap.query_is('SELECT CONCAT(JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.key[0]'')), ''-'', JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.key[1]''))) FROM partman.part_config WHERE table_name = ''d_cmp''',
                  '2-2', 'composite DESC: position is the lowest key moved');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d_cmp'', ''t.src2'', ''{"batch_size": 2, "order": "DESC"}'')', 'composite DESC: resume');
CALL tap.query_is('SELECT COUNT(*) FROM t.d_cmp', '5', 'composite DESC: every row after the resume');

-- delete_source with DESC: the source keeps the oldest rows
CREATE TABLE t.src3 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src3 SELECT id, created_at, v FROM t.src;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d_del'', ''t.src3'', ''{"batch_size": 5, "batches": 1, "order": "DESC", "delete_source": true}'')', 'DESC with delete_source, one batch');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.src3', '1,2,3,4,5,6,7', 'the source keeps the lowest keys');
CALL tap.query_is('SELECT GROUP_CONCAT(id ORDER BY id) FROM t.d_del', '8,9,10,11,12', 'the target has the highest keys');

-- refusals
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d_bad'', ''t.src'', ''{"order": "sideways"}'')',
  '^partman: option order must be .ASC. or .DESC.$', 'bad value refused');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d_bad'', ''t.src'', ''{"order": 5}'')',
  '^partman: option order must be .ASC. or .DESC.$', 'a number refused');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.d_asc'', NULL, ''{"order": "DESC"}'')',
  '^partman: option order DESC needs a source table', 'DESC refused for the pmax drain');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''d_bad''', '0', 'refusals leave no marker');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d_bad'', ''t.src'', ''{"batch_size": 20, "order": null}'')', 'order null is the default');
CALL tap.query_is('SELECT COUNT(*) FROM t.d_bad', '12', 'order null: all rows copied');

CALL tap.finish();
