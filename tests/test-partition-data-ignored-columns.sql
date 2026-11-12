-- partition_data_proc and undo_partition_proc option "ignored_columns" (a JSON array of column names): a column
-- that exists on one table only is left out, the destination column takes its default. Without the option the
-- two tables must still have the same columns. Refused: a name on neither table, the control column, a primary key
-- column, a value that is not an array of strings, and (partition_data_proc) a run without a source table.
CALL tap.plan(31);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- the source has an extra column, the managed table has one the source lacks (default 'dflt')
CREATE TABLE t.ig_src (id BIGINT NOT NULL, v INT NULL, legacy_audit VARCHAR(20) NULL, PRIMARY KEY (id));
INSERT INTO t.ig_src VALUES (1, 10, 'a'), (2, 20, 'b'), (3, 30, 'c'), (4, 40, 'd'), (5, 50, 'e'), (6, 60, 'f');
CREATE TABLE t.ig (id BIGINT NOT NULL, v INT NULL, note VARCHAR(20) NOT NULL DEFAULT 'dflt', PRIMARY KEY (id));
CALL partman.create_partition('t.ig', 'id', '4', '{"premake": 1}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig'', ''t.ig_src'', NULL)', '^partman: column note of ig is missing in ig_src; same columns needed$', 'without the option: still refused');
CALL tap.query_is('SELECT COUNT(*) FROM t.ig', '0', 'without the option: nothing copied');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig'', ''t.ig_src'', ''{"ignored_columns": ["legacy_audit"]}'')', '^partman: column note of ig is missing in ig_src; same columns needed$', 'one of the two columns ignored: the other still refused');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.ig'', ''t.ig_src'', ''{"ignored_columns": ["legacy_audit", "note"]}'')', 'both columns ignored: copy');
CALL tap.query_is('SELECT COUNT(*) FROM t.ig', '6', 'all rows copied');
CALL tap.query_is('SELECT SUM(v) FROM t.ig', '210', 'the other columns are intact');
CALL tap.query_is('SELECT COUNT(*) FROM t.ig WHERE note = ''dflt''', '6', 'the ignored destination column took its default');

-- only the source has the extra column
CREATE TABLE t.ig2_src (id BIGINT NOT NULL, v INT NULL, legacy_audit VARCHAR(20) NULL, PRIMARY KEY (id));
INSERT INTO t.ig2_src VALUES (1, 10, 'a'), (2, 20, 'b'), (3, 30, 'c'), (4, 40, 'd'), (5, 50, 'e'), (6, 60, 'f');
CREATE TABLE t.ig2 (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.ig2', 'id', '4', '{"premake": 1}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig2'', ''t.ig2_src'', ''{"batch_size": 2}'')', '^partman: column legacy_audit of ig2_src is missing in ig2; same columns needed$', 'extra source column: refused without the option');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.ig2'', ''t.ig2_src'', ''{"batch_size": 2, "ignored_columns": ["legacy_audit"]}'')', 'extra source column: copy in batches');
CALL tap.query_is('SELECT COUNT(*) FROM t.ig2', '6', 'extra source column: all rows copied');

-- refusals, before any row moves
CREATE TABLE t.ig3 (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.ig3', 'id', '4', '{"premake": 1}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig3'', ''t.ig2_src'', ''{"ignored_columns": ["nope"]}'')', '^partman: ignored column nope exists in neither ig2_src nor ig3$', 'unknown name');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig3'', ''t.ig2_src'', ''{"ignored_columns": ["legacy_audit", "id"]}'')', '^partman: ignored column id is the control column$', 'control column');
CREATE TABLE t.ig4_src (id BIGINT NOT NULL, k INT NOT NULL, v INT NULL, PRIMARY KEY (id, k));
INSERT INTO t.ig4_src VALUES (1, 1, 10), (1, 2, 20), (2, 1, 30);
CREATE TABLE t.ig4 (id BIGINT NOT NULL, k INT NOT NULL, v INT NULL, PRIMARY KEY (id, k));
CALL partman.create_partition('t.ig4', 'id', '4', '{"premake": 1}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig4'', ''t.ig4_src'', ''{"ignored_columns": ["k"]}'')', '^partman: ignored column k is part of the primary key$', 'primary key column');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig3'', ''t.ig2_src'', ''{"ignored_columns": "v"}'')', '^partman: option ignored_columns must be a JSON array of column names$', 'a string is not an array');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig3'', ''t.ig2_src'', ''{"ignored_columns": [1]}'')', '^partman: option ignored_columns must be a JSON array of column names$', 'a number inside the array');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig3'', NULL, ''{"ignored_columns": ["v"]}'')', '^partman: option ignored_columns needs a source table$', 'no source table');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig3'', ''t.ig2_src'', ''{"ignored_columns": [""]}'')', '^partman: invalid ignored column name: ', 'an empty name');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig3'', ''t.ig2_src'', ''{"ignored_columns": ["a,b"]}'')', '^partman: invalid ignored column name: ', 'a name with a comma');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig3'', ''t.ig2_src'', ''{"ignored_columns": ["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]}'')', '^partman: invalid ignored column name: ', 'a name of 65 characters');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ig3'', ''t.ig2_src'', ''{"ignored_columns": [null]}'')', '^partman: option ignored_columns must be a JSON array of column names$', 'a JSON null inside the array');
CALL tap.query_is('SELECT COUNT(*) FROM t.ig3', '0', 'refusals: nothing copied');

-- undo_partition_proc: the target has an extra column
CREATE TABLE t.ig_u (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.ig_u', 'id', '4', '{"premake": 1}');
INSERT INTO t.ig_u VALUES (1, 10), (2, 20), (3, 30), (4, 40), (5, 50), (6, 60);
CREATE TABLE t.ig_u_tgt (id BIGINT NOT NULL, v INT NULL, legacy_audit VARCHAR(20) NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.ig_u'', ''t.ig_u_tgt'', NULL)', '^partman: column legacy_audit of ig_u_tgt is missing in ig_u; same columns needed$', 'undo without the option: refused');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.ig_u'', ''t.ig_u_tgt'', ''{"ignored_columns": ["nope"]}'')', '^partman: ignored column nope exists in neither ig_u nor ig_u_tgt$', 'undo: unknown name');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.ig_u'', ''t.ig_u_tgt'', ''{"ignored_columns": ["id"]}'')', '^partman: ignored column id is the control column$', 'undo: control column');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.ig_u'', ''t.ig_u_tgt'', ''{"ignored_columns": [""]}'')', '^partman: invalid ignored column name: ', 'undo: an empty name');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.ig_u'', ''t.ig_u_tgt'', ''{"ignored_columns": ["a,b"]}'')', '^partman: invalid ignored column name: ', 'undo: a name with a comma');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.ig_u'', ''t.ig_u_tgt'', ''{"ignored_columns": ["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]}'')', '^partman: invalid ignored column name: ', 'undo: a name of 65 characters');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.ig_u'', ''t.ig_u_tgt'', ''{"ignored_columns": [null]}'')', '^partman: option ignored_columns must be a JSON array of column names$', 'undo: a JSON null inside the array');
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.ig_u'', ''t.ig_u_tgt'', ''{"ignored_columns": ["legacy_audit"]}'')', 'undo with the option');
CALL tap.query_is('SELECT COUNT(*) FROM t.ig_u_tgt', '6', 'undo: all rows moved');
CALL tap.query_is('SELECT COUNT(*) FROM t.ig_u_tgt WHERE legacy_audit IS NULL', '6', 'undo: the ignored target column took its default');

CALL tap.finish();
