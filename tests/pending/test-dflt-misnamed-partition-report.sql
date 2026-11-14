-- PENDING: a partition whose name does not match its bound (hand made REORGANIZE) is not reported anywhere:
-- partition_gap_fill plans nothing (bounds are contiguous), check_default only reads pmax, maintenance logs
-- nothing. A DBA expects an alert in part_log so the odd name is found before retention or a drop-by-name
-- acts on it. Source: PGP #776 family (retention works from real child boundaries, custom/wide partitions)
-- and research item A20/C2 (gaps-tools-issues.md). Expected: run_maintenance leaves an `alert` row for table x
-- that names p20261299; nothing else changes.
CALL tap.plan(5);
CALL tap.set_now('2026-12-02 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.x (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.x', 'created_at', '1 day', '{"premake": 5, "start_partition": "2026-12-01"}');
INSERT INTO t.x VALUES (1, '2026-12-03 10:00:00'), (2, '2026-12-04 10:00:00');
ALTER TABLE t.x REORGANIZE PARTITION p20261204 INTO (PARTITION p20261299 VALUES LESS THAN ('2026-12-05'));

CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance runs');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''x'' AND status = ''alert'' AND message LIKE ''%p20261299%''', '1', 'an alert names the partition whose name does not match its bound');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''x'' AND status = ''error''', '0', 'not an error');
CALL tap.query_is('SELECT COUNT(*) FROM t.x', '2', 'rows untouched');
CALL tap.partitions_are('t', 'x', 'p20261201,p20261202,p20261203,p20261299,p20261205,p20261206,p20261207,pmax', 'layout untouched');

CALL tap.finish();
