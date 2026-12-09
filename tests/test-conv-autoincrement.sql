-- Huge-table conversion: the AUTO_INCREMENT counter across the swap. The copy (INSERT ... SELECT with explicit ids)
-- moves the counter of the new table past the highest id copied, the tail moves it again, and the first INSERT after
-- the swap gets a fresh id. The case where the old table's counter was ahead of its highest id is in
-- tests/pending/test-conv-autoincrement-old-counter.sql.
-- Plan: 12 assertions.
CALL tap.plan(12);
CALL tap.set_now('2026-11-10 12:00:00');
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
SET @partman_quiet = 1;

CREATE TABLE t.digits (d INT NOT NULL PRIMARY KEY);
INSERT INTO t.digits VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9);
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id), KEY ix_v (v));
INSERT INTO t.ev (created_at, v)
  SELECT TIMESTAMP('2026-11-01 00:00:00') + INTERVAL (n DIV 30) DAY + INTERVAL (n MOD 30) HOUR, n
    FROM (SELECT a.d + 10 * b.d + 100 * c.d AS n FROM t.digits a, t.digits b, t.digits c WHERE c.d < 3) x ORDER BY n;
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL tap.query_is('SELECT AUTO_INCREMENT IS NULL OR AUTO_INCREMENT = 1 FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new''', '1',
                  'a new table made with LIKE starts its counter at 1');
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-01", "premake": 4}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', '{"batch_size": 100}');
CALL tap.query_is('SELECT AUTO_INCREMENT >= (SELECT MAX(id) + 1 FROM t.ev_new) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new''', '1',
                  'after the copy the new counter is past the highest id copied');

-- 40 late rows in the old table (ids 301..340), then the swap and the tail
INSERT INTO t.ev (created_at, v)
  SELECT '2026-11-10 06:00:00' + INTERVAL n MINUTE, 1000 + n FROM (SELECT a.d + 10 * b.d AS n FROM t.digits a, t.digits b) x WHERE n < 40;
SET @wm = (SELECT MAX(id) FROM t.ev_new);
RENAME TABLE t.ev TO t.ev_old, t.ev_new TO t.ev;
INSERT INTO t.ev SELECT * FROM t.ev_old WHERE id > @wm;
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '340', 'setup: swapped and the tail copied');
SET @maxold = (SELECT MAX(id) FROM t.ev_old);
CALL tap.query_is('SELECT @maxold >= 340', '1', 'the highest id of the old table (the ids may have a gap: a bulk INSERT ... SELECT reserves ids)');
CALL tap.query_is('SELECT AUTO_INCREMENT >= (SELECT MAX(id) FROM t.ev_old) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''', '1',
                  'after the swap the counter of the new table is >= the highest id of the old one');
CALL tap.query_is('SELECT AUTO_INCREMENT = @maxold + 1 FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''', '1',
                  'the counter is exactly max(id) + 1');
CALL tap.lives_ok('INSERT INTO t.ev (created_at, v) VALUES (''2026-11-10 13:00:00'', 7)', 'a new INSERT after the swap: no collision');
CALL tap.query_is('SELECT MAX(id) = @maxold + 1 FROM t.ev', '1', 'it got the next id');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_old WHERE id = @maxold + 1', '0', 'the new id is not in the old table');
CALL tap.query_is('SELECT COUNT(*) - COUNT(DISTINCT id) FROM t.ev', '0', 'every id once');
CALL tap.query_is('SELECT AUTO_INCREMENT = @maxold + 2 FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''', '1',
                  'the counter moved one more');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_old', '340', 'the old table is untouched');

CALL tap.finish();
