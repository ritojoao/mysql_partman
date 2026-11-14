-- Per-partition maintenance by hand (ANALYZE / CHECK / REBUILD / OPTIMIZE PARTITION) on a managed table: the layout and the
-- product's metadata (part_config, part_log) stay as they were, maintenance keeps working, run_analyze works, and InnoDB
-- keeps persistent statistics per partition (mysql.innodb_index_stats, table_name "<table>#P#<partition>").
-- Sources: MySQL manual "Maintenance of Partitions". REPAIR PARTITION is not tested (MyISAM style, needs IGNORE).
-- On MySQL OPTIMIZE PARTITION rebuilds the whole InnoDB table ("Table does not support optimize on partitions").
CALL tap.plan(18);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, user_id INT NOT NULL, PRIMARY KEY (id, created_at), KEY ix_user (user_id));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
INSERT INTO t.events (created_at, user_id) SELECT '2026-11-10 08:00:00', 1 FROM information_schema.COLUMNS LIMIT 200;
INSERT INTO t.events (created_at, user_id) SELECT '2026-11-11 08:00:00', 2 FROM information_schema.COLUMNS LIMIT 100;
INSERT INTO t.events (created_at, user_id) SELECT '2026-11-12 08:00:00', 3 FROM information_schema.COLUMNS LIMIT 50;
SET @cfg_before = (SELECT SHA2(GROUP_CONCAT(CONCAT_WS('|', table_schema, table_name, partition_type, partition_method, premake, retention, retention_keep_table)
                                           ORDER BY table_schema, table_name), 256) FROM partman.part_config);
SET @log_before = (SELECT COUNT(*) FROM partman.part_log);
SET @layout_before = (SELECT GROUP_CONCAT(CONCAT(PARTITION_NAME, ':', PARTITION_DESCRIPTION) ORDER BY PARTITION_ORDINAL_POSITION)
                        FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'events');

CALL tap.lives_ok('ALTER TABLE t.events ANALYZE PARTITION p20261110, p20261111', 'ANALYZE PARTITION');
CALL tap.lives_ok('ALTER TABLE t.events CHECK PARTITION p20261110', 'CHECK PARTITION');
CALL tap.lives_ok('ALTER TABLE t.events REBUILD PARTITION p20261111', 'REBUILD PARTITION');
CALL tap.lives_ok('ALTER TABLE t.events OPTIMIZE PARTITION p20261112', 'OPTIMIZE PARTITION');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '350', 'no row lost');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(PARTITION_NAME, '':'', PARTITION_DESCRIPTION) ORDER BY PARTITION_ORDINAL_POSITION)
                    FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events''', @layout_before, 'partition names and bounds unchanged');
CALL tap.query_is('SELECT SHA2(GROUP_CONCAT(CONCAT_WS(''|'', table_schema, table_name, partition_type, partition_method, premake, retention, retention_keep_table)
                                           ORDER BY table_schema, table_name), 256) FROM partman.part_config', @cfg_before, 'part_config unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log', @log_before, 'nothing was logged by the manual statements');
CALL tap.query_is('SELECT COUNT(*) FROM t.events PARTITION (p20261110) FORCE INDEX (ix_user) WHERE user_id = 1', '200', 'the index of a rebuilt/analyzed partition still works');

-- the product carries on
CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance after the manual maintenance');
CALL tap.has_partition('t', 'events', 'p20261115', 'premake still created the next partition');
CALL tap.log_count_is('t.events', NULL, 'error', 0, 'no error logged');
CALL partman.show_partitions('t.events', 'ASC');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '7', 'show_partitions sees 6 days and pmax');

-- run_analyze
CALL tap.lives_ok('CALL partman.run_analyze(''t.events'')', 'run_analyze');
CALL tap.log_count_is('t.events', 'analyze', 'ok', 1, 'run_analyze logged it');

-- persistent statistics exist per partition (names are compared case-insensitively: MySQL "#p#", MariaDB "#P#")
CALL tap.query_is('SELECT COUNT(DISTINCT LOWER(table_name)) FROM mysql.innodb_index_stats WHERE database_name = ''t'' AND LOWER(table_name) LIKE ''events#p#%''',
                  '7', 'one statistics set per partition (6 days and pmax)');
CALL tap.query_is('SELECT COUNT(*) FROM mysql.innodb_index_stats WHERE database_name = ''t'' AND LOWER(table_name) = ''events#p#p20261110'' AND index_name = ''ix_user'' AND stat_name = ''n_diff_pfx01''',
                  '1', 'a secondary index has its own statistics in that partition');
CALL tap.query_is('SELECT stat_value FROM mysql.innodb_index_stats WHERE database_name = ''t'' AND LOWER(table_name) = ''events#p#p20261110'' AND index_name = ''ix_user'' AND stat_name = ''n_diff_pfx01''',
                  '1', 'one distinct user_id in p20261110');

CALL tap.finish();
