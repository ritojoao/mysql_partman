-- convert_cutover, day D in one call: a plain table of 2000 rows copied up to D-1 into ev_new, 50 rows written to the
-- old table after the copy. One call raises the counter, swaps the names with one RENAME, carries the tail, verifies and
-- moves the part_config row to the final name (the manual step 5 of docs/migrate_to_partman.md). A second table whose
-- new table is still empty is converted wholly by the tail, and one with a composite primary key by its first column.
-- Plan: 25 assertions.
CALL tap.plan(25);
CALL tap.set_now('2026-11-10 12:00:00');
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
SET @partman_quiet = 1;

CREATE TABLE t.digits (d INT NOT NULL PRIMARY KEY);
INSERT INTO t.digits VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9);
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, payload VARCHAR(20) NULL,
  PRIMARY KEY (id), KEY ix_v (v));
INSERT INTO t.ev (created_at, v, payload)
  SELECT TIMESTAMP('2026-10-31 00:00:00') + INTERVAL (n DIV 200) DAY + INTERVAL (n MOD 200) * 400 SECOND, n MOD 97, IF(n MOD 7 = 0, NULL, CONCAT('row-', n))
    FROM (SELECT a.d + 10 * b.d + 100 * c.d + 1000 * e.d AS n FROM t.digits a, t.digits b, t.digits c, t.digits e WHERE e.d < 2) x ORDER BY n;
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-10-31", "premake": 4}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', '{"batch_size": 500}');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '2000', 'setup: 2000 rows copied to ev_new');
INSERT INTO t.ev (created_at, v, payload)
  SELECT '2026-11-10 08:00:00' + INTERVAL n MINUTE, n, CONCAT('late-', n) FROM (SELECT a.d + 10 * b.d AS n FROM t.digits a, t.digits b) x WHERE n < 50;
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '2050', 'setup: 50 rows written to the old table after the copy');
SET @maxid = (SELECT MAX(id) FROM t.ev);

-- the call
CALL tap.lives_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"batch_size": 20}'')', 'convert_cutover');
CALL tap.query_is('SELECT COUNT(*) > 8 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '1', 'ev is the partitioned table');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_old'' AND PARTITION_NAME IS NOT NULL', '0', 'ev_old is the plain table');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new''', '0', 'ev_new no longer exists');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '2050', 'ev has every row, the tail included');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_old', '2050', 'ev_old is untouched');
CALL tap.partition_rows_is('t', 'ev', 'p20261110', 50, 'the tail went to the partition of day D');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'nothing in pmax');
CALL tap.query_is('SELECT (SELECT SUM(CRC32(CONCAT_WS(''|'', id, created_at, v, IFNULL(payload, ''-'')))) FROM t.ev) = (SELECT SUM(CRC32(CONCAT_WS(''|'', id, created_at, v, IFNULL(payload, ''-'')))) FROM t.ev_old)', '1', 'same checksum in ev and ev_old');
CALL tap.query_is('SELECT AUTO_INCREMENT >= @maxid + 1000 FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''', '1', 'the counter is max(id) + the default margin of 1000');
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-10 13:00:00', 7);
CALL tap.query_is('SELECT MAX(id) > @maxid + 999 FROM t.ev', '1', 'the first new id is beyond every id of the old table');
CALL tap.query_is('SELECT COUNT(*) - COUNT(DISTINCT id) FROM t.ev', '0', 'every id once');

-- part_config follows the swap by itself
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''ev''', '1', 'part_config names the final table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''ev_new''', '0', 'no row left for ev_new');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.ev'', NULL, FALSE)', 'maintenance runs on the final name');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_name = ''ev''', '1', 'the status view lists the final name');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND status = ''error''', '0', 'no error logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND statement LIKE ''RENAME TABLE%'' AND status = ''ok''', '1', 'the RENAME is logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND message LIKE ''tail: 50 rows%''', '1', 'the tail is logged with its 50 rows');

-- a second run of the same names says what happened (details in test-conv-cutover-refusals.sql)
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', NULL)', '^partman: already converted', 'a second call is refused with a clear message');

-- a new table still empty: everything comes by the tail
CREATE TABLE t.em (id INT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id));
INSERT INTO t.em (created_at) VALUES ('2026-11-08 10:00:00'), ('2026-11-09 10:00:00'), ('2026-11-10 10:00:00');
CREATE TABLE t.em_new LIKE t.em;
ALTER TABLE t.em_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.em_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL tap.lives_ok('CALL partman.convert_cutover(''t.em'', ''t.em_new'', NULL)', 'cutover with an empty new table');
CALL tap.query_is('SELECT COUNT(*) FROM t.em', '3', 'the tail carried the three rows');

-- a composite primary key: the first column finds the tail, both identify a row
CREATE TABLE t.cp (id INT NOT NULL, seq INT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, seq));
INSERT INTO t.cp VALUES (1, 1, '2026-11-08 10:00:00'), (1, 2, '2026-11-08 11:00:00'), (2, 1, '2026-11-09 10:00:00');
CREATE TABLE t.cp_new LIKE t.cp;
ALTER TABLE t.cp_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, seq, created_at);
CALL partman.create_partition('t.cp_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
INSERT INTO t.cp_new SELECT * FROM t.cp WHERE id = 1 AND seq = 1;
INSERT INTO t.cp VALUES (2, 2, '2026-11-10 09:00:00');
CALL partman.convert_cutover('t.cp', 't.cp_new', NULL);
CALL tap.query_is('SELECT COUNT(*) FROM t.cp', '4', 'composite key: the rows of the same first column and of higher ones are carried');

CALL tap.finish();
