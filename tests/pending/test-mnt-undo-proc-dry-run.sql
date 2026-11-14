-- PENDING: no dry_run
-- undo_partition_proc has no dry_run option: it rejects the key, so a DBA cannot preview the data move that
-- empties a partitioned table into a plain one (rows, batches, partitions that would go). Expected: with
-- {"dry_run": true} the call succeeds, moves nothing, leaves undo_in_progress at 0 and logs dry_run rows only.
-- Source: gaps-tools-issues.md Top 15 item 6 (dry-run mode for every mutating procedure); no single PGP issue number.
CALL tap.plan(6);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.a (id BIGINT NOT NULL, seq INT NOT NULL, v INT NULL, PRIMARY KEY (id, seq));
CALL partman.create_partition('t.a', 'id', '10', '{"premake": 2}');
INSERT INTO t.a SELECT i.n, s.n, i.n * 10 + s.n
  FROM (SELECT 1 n UNION SELECT 5 UNION SELECT 12 UNION SELECT 18 UNION SELECT 25) i,
       (SELECT 1 n UNION SELECT 2 UNION SELECT 3) s;
CREATE TABLE t.a_plain (id BIGINT NOT NULL, seq INT NOT NULL, v INT NULL, PRIMARY KEY (id, seq));
CALL tap.query_is('SELECT COUNT(*) FROM t.a', '15', 'setup: 15 rows');
SET @layout = (SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'a');

CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.a'', ''t.a_plain'', ''{"batch_size": 4, "dry_run": true}'')', 'undo_partition_proc accepts dry_run');
CALL tap.query_is('SELECT COUNT(*) FROM t.a_plain', '0', 'dry run moved no row');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) = @layout FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''a''', '1', 'dry run left the partitions alone');
CALL tap.query_is('SELECT undo_in_progress FROM partman.part_config WHERE table_name = ''a''', '0', 'undo_in_progress stays 0');
CALL tap.query_is('SELECT COUNT(*) > 0 FROM partman.part_log WHERE table_name = ''a'' AND action = ''undo'' AND status = ''dry_run''', '1', 'a dry_run row is logged');
CALL tap.finish();
