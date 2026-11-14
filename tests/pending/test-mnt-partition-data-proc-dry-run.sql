-- PENDING: no dry_run
-- partition_data_proc has no dry_run option: it rejects the key, so a DBA cannot preview a pmax drain or a
-- conversion data move (batches, partitions that would be created, rows that would move) before running it on
-- a large table. Expected: with {"dry_run": true} the call succeeds, moves nothing, leaves partition_data_in_progress
-- at 0 and logs dry_run rows only.
-- Source: gaps-tools-issues.md Top 15 item 6 (dry-run mode for every mutating procedure); no single PGP issue number.
CALL tap.plan(6);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.pd (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.pd', 'c', '1 day', '{"premake": 1}');
INSERT INTO t.pd (c) VALUES ('2026-11-10 05:00:00'), ('2026-11-14 05:00:00'), ('2026-11-15 05:00:00'), ('2026-11-16 05:00:00');
CALL tap.query_is('SELECT COUNT(*) FROM t.pd PARTITION (pmax)', '3', 'setup: three rows wait in pmax');
SET @layout = (SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'pd');

CALL tap.lives_ok('CALL partman.partition_data_proc(''t.pd'', NULL, ''{"dry_run": true}'')', 'partition_data_proc accepts dry_run');
CALL tap.query_is('SELECT COUNT(*) FROM t.pd PARTITION (pmax)', '3', 'dry run moved no row out of pmax');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) = @layout FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''pd''', '1', 'dry run created no partition');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''pd''', '0', 'partition_data_in_progress stays 0');
CALL tap.query_is('SELECT COUNT(*) > 0 FROM partman.part_log WHERE table_name = ''pd'' AND action = ''partition_data'' AND status = ''dry_run''', '1', 'a dry_run row is logged');
CALL tap.finish();
