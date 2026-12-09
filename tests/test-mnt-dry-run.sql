-- Every procedure that changes partitions and has a dry run (run_maintenance_table, drop_partition,
-- drop_partition_time, drop_partition_id, create_partition, partition_gap_fill) leaves the table, its rows, the
-- archive schema and the part_config row exactly as they were, and only writes dry_run rows to part_log.
-- partition_data_proc and undo_partition_proc have no dry run: see tests/pending/.
CALL tap.plan(28);
CALL tap.set_now('2026-11-01 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.dr (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.dr', 'c', '1 day', '{"premake": 1, "retention": "2 days", "retention_keep_table": 1, "retention_schema": "t_archive"}');
INSERT INTO t.dr (c) VALUES ('2026-11-01 05:00:00'), ('2026-11-02 05:00:00'), ('2026-11-05 05:00:00');
CALL tap.set_now('2026-11-06 12:00:00');
CALL partman.run_maintenance_table('t.dr', NULL, 0);
-- a partition that spans two days (gap fill target)
ALTER TABLE t.dr REORGANIZE PARTITION p20261105, p20261106 INTO (PARTITION p20261106 VALUES LESS THAN ('2026-11-07 00:00:00'));
-- the premake is behind and the retention is due
UPDATE partman.part_config SET premake = 6 WHERE table_name = 'dr';
CALL tap.set_now('2026-11-09 12:00:00');

CREATE TABLE t.di (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.di', 'id', '100', '{"premake": 1}');
INSERT INTO t.di VALUES (5), (150), (250);
CALL partman.run_maintenance_table('t.di', NULL, 0);
ALTER TABLE t.di REORGANIZE PARTITION p100, p200 INTO (PARTITION p200 VALUES LESS THAN (300));

CREATE TABLE t.dn (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
INSERT INTO t.dn (c) VALUES ('2026-11-09 05:00:00');

-- state fingerprint of everything a real call would touch
CREATE TABLE t.state (what VARCHAR(20) PRIMARY KEY, fp TEXT);
DELIMITER $$
CREATE PROCEDURE t.snap(IN p_what VARCHAR(20))
BEGIN
  REPLACE INTO t.state VALUES (p_what, CONCAT_WS('|',
    (SELECT GROUP_CONCAT(CONCAT(TABLE_NAME, ':', PARTITION_NAME, ':', PARTITION_DESCRIPTION) ORDER BY TABLE_NAME, PARTITION_ORDINAL_POSITION)
       FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME IN ('dr', 'di')),
    (SELECT GROUP_CONCAT(TABLE_SCHEMA, '.', TABLE_NAME ORDER BY TABLE_SCHEMA, TABLE_NAME)
       FROM information_schema.TABLES WHERE TABLE_SCHEMA IN ('t', 't_archive')),
    (SELECT COUNT(*) FROM t.dr), (SELECT COUNT(*) FROM t.di),
    (SELECT GROUP_CONCAT(CONCAT_WS(',', table_name, premake, retention, partition_interval, IFNULL(maintenance_last_run, 'n'), automatic_maintenance) ORDER BY table_name) FROM partman.part_config)));
END$$
DELIMITER ;
CALL t.snap('before');
SET @mark = (SELECT COALESCE(MAX(id), 0) FROM partman.part_log);
SET @cfg_before = (SELECT COUNT(*) FROM partman.part_config);

-- run_maintenance_table, one table
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.dr'', NULL, 1)', 'run_maintenance_table dry run on one table');
CALL t.snap('after');
CALL tap.query_is('SELECT (SELECT fp FROM t.state WHERE what = ''before'') = (SELECT fp FROM t.state WHERE what = ''after'')', '1', 'run_maintenance_table dry run: partitions, tables, rows and config unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE id > @mark AND status = ''ok''', '0', 'no ok row for premake or retention');
CALL tap.query_is('SELECT GROUP_CONCAT(DISTINCT action ORDER BY action) FROM partman.part_log WHERE status = ''dry_run'' AND table_name = ''dr''', 'premake,retention', 'dry_run rows for what would have been done');
CALL tap.query_is('SELECT COUNT(*) > 0 FROM partman.part_log WHERE status = ''dry_run'' AND action = ''retention'' AND statement LIKE ''%EXCHANGE PARTITION%''', '1', 'the retention dry run shows the EXCHANGE it would run');

-- run_maintenance_table, all tables (NULL)
CALL tap.lives_ok('CALL partman.run_maintenance_table(NULL, NULL, 1)', 'run_maintenance_table dry run on every table');
CALL t.snap('after');
CALL tap.query_is('SELECT (SELECT fp FROM t.state WHERE what = ''before'') = (SELECT fp FROM t.state WHERE what = ''after'')', '1', 'all tables: still unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE id > @mark AND status = ''ok''', '0', 'all tables: no ok row');

-- drop_partition (options)
CALL tap.lives_ok('CALL partman.drop_partition(''t.dr'', ''{"retention": "2 days", "keep_table": 1, "retention_schema": "t_archive", "dry_run": true}'')', 'drop_partition dry run');
CALL t.snap('after');
CALL tap.query_is('SELECT (SELECT fp FROM t.state WHERE what = ''before'') = (SELECT fp FROM t.state WHERE what = ''after'')', '1', 'drop_partition dry run: unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE id > @mark AND status = ''ok''', '0', 'drop_partition dry run: no ok row');

-- drop_partition_time and drop_partition_id
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.dr'', ''1 day'', 1, ''t_archive'', TRUE)', 'drop_partition_time dry run');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.dr'', ''1 day'', 0, NULL, TRUE)', 'drop_partition_time dry run, keep_table 0');
CALL tap.lives_ok('CALL partman.drop_partition_id(''t.di'', ''50'', 0, NULL, TRUE)', 'drop_partition_id dry run');
CALL t.snap('after');
CALL tap.query_is('SELECT (SELECT fp FROM t.state WHERE what = ''before'') = (SELECT fp FROM t.state WHERE what = ''after'')', '1', 'drop_partition_time and _id dry runs: unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''dry_run'' AND table_name = ''di'' AND action = ''retention''', '1', 'drop_partition_id logged its dry run');

-- create_partition on a new table: no partitioning, no config row
CALL tap.lives_ok('CALL partman.create_partition(''t.dn'', ''c'', ''1 day'', ''{"premake": 3, "allow_copy": true, "dry_run": true}'')', 'create_partition dry run');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''dn'' AND PARTITION_NAME IS NOT NULL', '0', 'create_partition dry run: the table is still not partitioned');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''dn''', '0', 'and no part_config row');
CALL tap.query_is('SELECT COUNT(*) FROM t.dn', '1', 'and its rows are intact');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dn'' AND status = ''dry_run''', '1', 'one dry_run row logged');

-- partition_gap_fill
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.dr'', 1)', 'partition_gap_fill dry run on the time table');
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.di'', 1)', 'partition_gap_fill dry run on the id table');
CALL t.snap('after');
CALL tap.query_is('SELECT (SELECT fp FROM t.state WHERE what = ''before'') = (SELECT fp FROM t.state WHERE what = ''after'')', '1', 'partition_gap_fill dry runs: unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''dry_run'' AND action = ''gap_fill''', '2', 'one gap_fill dry_run row per table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE id > @mark AND status <> ''dry_run''', '0', 'in the whole file no dry run produced a row other than dry_run');

-- the real calls do what the dry runs announced
SET @stmt = (SELECT statement FROM partman.part_log WHERE status = 'dry_run' AND action = 'gap_fill' AND table_name = 'dr' LIMIT 1);
CALL partman.partition_gap_fill('t.dr', 0);
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''ok'' AND action = ''gap_fill'' AND statement = @stmt', '1', 'the real gap fill ran the statement the dry run showed');
CALL partman.run_maintenance_table('t.dr', NULL, 0);
CALL tap.has_partition('t', 'dr', 'p20261115', 'the real maintenance made the premake the dry run announced');
CALL tap.finish();
