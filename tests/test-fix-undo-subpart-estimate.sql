-- dry_run of undo_partition_proc on a subpartitioned table counts the rows of every subpartition
CALL tap.plan(3);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.h (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_partition('t.h', 'd', '1 day',
  '{"premake": 1, "sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 4}');
INSERT INTO t.h VALUES (1, '2026-11-10 08:00:00'), (2, '2026-11-10 08:00:00'), (3, '2026-11-10 08:00:00'),
  (4, '2026-11-10 08:00:00'), (5, '2026-11-10 08:00:00'), (6, '2026-11-10 08:00:00'), (7, '2026-11-10 08:00:00'),
  (8, '2026-11-10 08:00:00');
ANALYZE TABLE t.h;
CREATE TABLE t.h_plain (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));

CALL tap.query_is('SELECT COUNT(*) FROM t.h PARTITION (p20261110sp0)', '2', 'the rows are spread over the subpartitions');
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.h'', ''t.h_plain'', ''{"dry_run": true}'')', 'dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE message LIKE ''move about 8 rows into %''', '1', 'all 8 rows estimated');

CALL tap.finish();
