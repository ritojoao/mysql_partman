-- dry_run estimates rows from current statistics, not from the copy MySQL caches in information_schema, and
-- leaves information_schema_stats_expiry as it found it.
CALL tap.plan(3);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 86400');

CREATE TABLE t.s (id BIGINT NOT NULL PRIMARY KEY, created_at DATETIME NOT NULL) STATS_PERSISTENT = 1, STATS_AUTO_RECALC = 0;
CREATE TABLE t.d (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.d', 'created_at', '1 day', '{"start_partition": "2026-11-10", "premake": 1}');
-- fill the cache while the source is empty
ANALYZE TABLE t.s;
SELECT TABLE_ROWS INTO @before FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 's';
INSERT INTO t.s VALUES (1, '2026-11-10'), (2, '2026-11-10'), (3, '2026-11-10'), (4, '2026-11-10'), (5, '2026-11-10');

CALL partman.partition_data_proc('t.d', 't.s', '{"dry_run": true, "batch_size": 2}');
CALL tap.query_is('SELECT message LIKE ''%about 3 batches for about 5 rows'' FROM partman.partman_result WHERE statement IS NULL',
                  '1', 'the plan counts the rows loaded since the statistics were cached');
CALL tap.skip_mariadb(1, 'no information_schema_stats_expiry');
CALL tap.query_is('SELECT @@SESSION.information_schema_stats_expiry', '86400', 'the session setting is restored');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '0', 'nothing moved');

CALL tap.finish();
