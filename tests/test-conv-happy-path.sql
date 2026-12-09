-- Huge-table conversion, whole path (docs/migrate_to_partman.md, section B): a plain table of 20000 rows becomes a
-- partitioned one. ev_new is created empty and partitioned, partition_data_proc copies it in batches, on day D one
-- atomic RENAME TABLE swaps the names, the rows written since the copy are carried over (the tail), the counts and a
-- row checksum agree, and part_config is moved to the final name (step 5 of the guide).
-- Plan: 32 assertions.
CALL tap.plan(32);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- 20000 rows, 400 a day from 2026-09-21 to 2026-11-09 (D-1); a secondary index on v
CREATE TABLE t.digits (d INT NOT NULL PRIMARY KEY);
INSERT INTO t.digits VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9);
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, payload VARCHAR(20) NULL,
  PRIMARY KEY (id), KEY ix_v (v));
INSERT INTO t.ev (created_at, v, payload)
  SELECT TIMESTAMP('2026-09-21 00:00:00') + INTERVAL (n DIV 400) DAY + INTERVAL (n MOD 400) * 200 SECOND, n MOD 97, CONCAT('row-', n)
    FROM (SELECT a.d + 10 * b.d + 100 * c.d + 1000 * e.d + 10000 * f.d AS n
            FROM t.digits a, t.digits b, t.digits c, t.digits e, t.digits f WHERE f.d < 2) x ORDER BY n;
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '20000', 'setup: 20000 rows in the plain table');
CALL tap.query_is('SELECT MAX(DATE(created_at)) FROM t.ev', '2026-11-09', 'setup: the newest row is from D-1');

-- 1. the new table: same columns, the partition column in the primary key
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL tap.lives_ok('CALL partman.create_partition(''t.ev_new'', ''created_at'', ''1 day'', ''{"start_partition": "2026-09-21", "premake": 4}'')',
                  'create_partition on the empty new table');
CALL tap.has_partition('t', 'ev_new', 'p20260921', 'first partition is the day of the oldest row');
CALL tap.has_partition('t', 'ev_new', 'p20261114', 'premake: four days ahead of D');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '0', 'the new table starts empty');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new'' AND INDEX_NAME = ''ix_v''',
                  '1', 'the secondary index came with LIKE');

-- 2. the copy up to D-1, in batches
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.ev_new'', ''t.ev'', ''{"batch_size": 2500}'')', 'copy in batches of 2500');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '20000', 'every row copied');
CALL tap.partition_rows_is('t', 'ev_new', 'pmax', 0, 'nothing landed in pmax');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev_new'' AND action = ''partition_data'' AND message LIKE ''batch %''',
                  '8', 'eight batches of 2500');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev_new'' AND action = ''partition_data'' AND message LIKE ''done: 20000 rows%''',
                  '1', 'done logged');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, ''/'', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''ev_new''',
                  '0/1', 'marker and position cleared');

-- day D: 50 rows arrive in the old table after the last copy
INSERT INTO t.ev (created_at, v, payload)
  SELECT '2026-11-10 08:00:00' + INTERVAL n MINUTE, n, CONCAT('late-', n)
    FROM (SELECT a.d + 10 * b.d AS n FROM t.digits a, t.digits b) x WHERE n < 50;
SET @wm = (SELECT MAX(id) FROM t.ev_new);
CALL tap.query_is('SELECT @wm', '20000', 'watermark: the highest id copied');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '20050', 'the old table has 50 rows more');

-- the swap: one atomic RENAME, then the tail
CALL tap.lives_ok('RENAME TABLE t.ev TO t.ev_old, t.ev_new TO t.ev', 'one RENAME swaps the two names');
CALL tap.query_is('SELECT COUNT(*) > 40 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL',
                  '1', 'ev is now the partitioned table');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_old'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'ev_old is the plain table');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '20000', 'before the tail: the new table has what was copied');
CALL tap.lives_ok('INSERT INTO t.ev SELECT * FROM t.ev_old WHERE id > @wm', 'the tail');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '20050', 'after the tail: all rows');
CALL tap.partition_rows_is('t', 'ev', 'p20261110', 50, 'the tail went to the partition of day D');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'still nothing in pmax');

-- the checks of the guide, with a row checksum and a row-by-row diff in both directions
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM t.ev) = (SELECT COUNT(*) FROM t.ev_old)', '1', 'same count in ev and ev_old');
CALL tap.query_is('SELECT (SELECT SUM(CRC32(CONCAT_WS(''|'', id, created_at, v, payload))) FROM t.ev) = (SELECT SUM(CRC32(CONCAT_WS(''|'', id, created_at, v, payload))) FROM t.ev_old)',
                  '1', 'same checksum in ev and ev_old');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev o WHERE NOT EXISTS (SELECT 1 FROM t.ev_old p WHERE p.id = o.id AND p.created_at = o.created_at AND p.v = o.v AND p.payload <=> o.payload)',
                  '0', 'no row of ev is missing from ev_old');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_old o WHERE NOT EXISTS (SELECT 1 FROM t.ev p WHERE p.id = o.id AND p.created_at = o.created_at AND p.v = o.v AND p.payload <=> o.payload)',
                  '0', 'no row of ev_old is missing from ev');

-- part_config follows the swap only after the guide's step 5
CALL tap.throws_ok('CALL partman.run_maintenance_table(''t.ev'', NULL, FALSE)', '^partman: not managed: t.ev',
                   'before step 5 the final name is not managed: part_config still says ev_new');
UPDATE partman.part_config SET table_name = 'ev' WHERE table_schema = 't' AND table_name = 'ev_new';
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''ev''', '1', 'step 5: part_config names the final table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_schema = ''t'' AND table_name = ''ev_new''', '0', 'step 5: no row left for ev_new');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.ev'', NULL, FALSE)', 'maintenance runs on the swapped table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_name = ''ev''', '1', 'the status view lists the final name');

CALL tap.finish();
