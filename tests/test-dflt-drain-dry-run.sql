-- Pins dry_run of partition_data_proc on a pmax drain: a DBA previews the
-- plan of a pmax drain before running it. Source: research Top 15 item 6 (dry-run mode for every mutating
-- procedure: retention, drain, convert, reorganize), gaps-tools-issues.md; no single PGP issue (PGP #620 family for the drain).
-- {"dry_run": true} returns the statements it would run, in partman.partman_result, and changes nothing:
-- no row moves, no partition is created, no marker, no position, no partition_data log row other than the dry_run one.
CALL tap.plan(9);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.p (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.p', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.p VALUES (1, '2026-12-01 10:00:00', 1), (2, '2026-12-02 10:00:00', 2), (3, '2026-12-03 10:00:00', 3);
CREATE TABLE t.before_parts AS
  SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) AS parts FROM information_schema.PARTITIONS
   WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'p';
CALL tap.partition_rows_is('t', 'p', 'pmax', 3, 'all rows start in pmax');

CALL tap.lives_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"batch_size": 2, "dry_run": true}'')', 'dry run is accepted');
CALL tap.query_is('SELECT COUNT(*) > 0 FROM partman.partman_result', '1', 'dry run returns a plan');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE statement LIKE ''%REORGANIZE PARTITION%''', '1', 'plan names the REORGANIZE it would run');
CALL tap.partition_rows_is('t', 'p', 'pmax', 3, 'dry run moved no row');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) = (SELECT parts FROM t.before_parts) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''p''', '1', 'dry run created no partition');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''p''', '0', 'dry run left no marker');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''partition_data'' AND status <> ''dry_run''', '0', 'dry run logged no work');
CALL tap.query_is('SELECT partition_data_position IS NULL FROM partman.part_config WHERE table_name = ''p''', '1', 'dry run left no position');

CALL tap.finish();
