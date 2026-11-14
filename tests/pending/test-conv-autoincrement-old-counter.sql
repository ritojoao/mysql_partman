-- PENDING: no AUTO_INCREMENT carry-over: the swap target counter follows its own max(id), not the counter of the old table
-- Source: docs/migrate_to_partman.md section B has no step for the counter; gaps-tools-issues.md B11 (assert the
-- new table's AUTO_INCREMENT is at least the old one's before the swap).
-- A DBA expects ids already handed out by the old table (and then deleted) not to be reused after the swap:
-- they may sit in logs, queues or other systems. The old table here has handed out ids up to its counter, the top rows
-- were deleted, and the new table (filled by the copy) has a smaller counter.
-- Run by hand: mysql ... < tests/pending/test-conv-autoincrement-old-counter.sql (not part of tests/run.sh).
CALL tap.plan(3);
CALL tap.set_now('2026-11-10 12:00:00');
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
SET @partman_quiet = 1;

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-01 00:00:00', 1), ('2026-11-02 00:00:00', 2), ('2026-11-03 00:00:00', 3),
  ('2026-11-04 00:00:00', 4), ('2026-11-05 00:00:00', 5), ('2026-11-06 00:00:00', 6);
DELETE FROM t.ev WHERE id > 3;
SET @old_counter = (SELECT AUTO_INCREMENT FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'ev');
CALL tap.query_is('SELECT @old_counter > (SELECT MAX(id) + 1 FROM t.ev)', '1', 'setup: the old counter is ahead of max(id) + 1');

CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-01", "premake": 4}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', NULL);
RENAME TABLE t.ev TO t.ev_old, t.ev_new TO t.ev;
CALL tap.query_is('SELECT AUTO_INCREMENT >= @old_counter FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''', '1',
                  'after the swap the new counter is >= the counter of the old table');
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-10 13:00:00', 9);
CALL tap.query_is('SELECT MAX(id) >= @old_counter FROM t.ev', '1', 'the next id was never handed out by the old table');

CALL tap.finish();
