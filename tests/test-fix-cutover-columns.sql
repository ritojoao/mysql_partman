-- convert_cutover copies the tail and the rollback rows by column name: a STORED generated column does not make the
-- copy fail, an INVISIBLE column (after the 16 the checksum reads) keeps its values, and a column generated on one side
-- only is refused before the RENAME.
-- Plan: 9 assertions.
CALL tap.plan(9);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.gc (id INT NOT NULL AUTO_INCREMENT PRIMARY KEY, created_at DATETIME NOT NULL, v INT NOT NULL,
  g INT AS (v * 2) STORED, c4 INT, c5 INT, c6 INT, c7 INT, c8 INT, c9 INT, c10 INT, c11 INT, c12 INT, c13 INT, c14 INT,
  c15 INT, c16 INT, hid INT DEFAULT 0 INVISIBLE);
INSERT INTO t.gc (created_at, v, hid) VALUES ('2026-11-08 10:00:00', 1, 11);
CREATE TABLE t.gc_new LIKE t.gc;
ALTER TABLE t.gc_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.gc_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.gc_new', 't.gc', NULL);
INSERT INTO t.gc (created_at, v, hid) VALUES ('2026-11-10 08:00:00', 2, 22);

CALL tap.lives_ok('CALL partman.convert_cutover(''t.gc'', ''t.gc_new'', NULL)', 'cutover with a generated column and a tail row');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(g, '':'', hid) ORDER BY id) FROM t.gc', '2:11,4:22', 'generated and invisible values in the live table');
INSERT INTO t.gc (created_at, v, hid) VALUES ('2026-11-10 09:00:00', 3, 33);
CALL tap.lives_ok('CALL partman.convert_cutover(''t.gc'', ''t.gc_new'', ''{"rollback": true}'')', 'rollback');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(g, '':'', hid) ORDER BY id) FROM t.gc', '2:11,4:22,6:33', 'and in the plain table after the rollback');

-- regular in the plain table, generated in the new one: the stored values would be recomputed
CREATE TABLE t.gm (id INT NOT NULL PRIMARY KEY, created_at DATETIME NOT NULL, v INT NOT NULL, g INT NULL);
INSERT INTO t.gm VALUES (1, '2026-11-08 10:00:00', 1, 777);
CREATE TABLE t.gm_new (id INT NOT NULL, created_at DATETIME NOT NULL, v INT NOT NULL, g INT AS (v * 2) STORED, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.gm_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.gm'', ''t.gm_new'', NULL)', '^partman: the two tables differ in the generated column g', 'refused');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.gm'', ''t.gm_new'', ''{"dry_run": true}'')', '^partman: the two tables differ in the generated column g', 'refused in a dry run too');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''gm_old''', '0', 'no name changed');
CALL tap.query_is('SELECT g FROM t.gm', '777', 'the value is kept');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''gm_new''', '1', 'part_config unchanged');
CALL tap.finish();
