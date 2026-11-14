-- cold tier: restore_partition, what it refuses and what a dry run shows. No LOAD DATA runs here (the round trip is
-- tests/shell/test-cold-restore-roundtrip.sh): no verified manifest row, a failed row, parquet and other formats, the partition
-- still in the managed table (allow_live), an existing archive table (replace), option errors, verify without a table, the
-- dry run for a file and an S3 target, and that a refused call creates nothing, logs no restore row and frees the lock.
CALL tap.plan(33);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
TRUNCATE partman.part_export;

SET @dir = COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/');
SET @dir = IF(RIGHT(@dir, 1) = '/', @dir, CONCAT(@dir, '/'));
SET @pfx = CONCAT('mpmrst_', SUBSTRING(REPLACE(UUID(), '-', ''), 1, 12));
SET @tgt = CONCAT('file://', @dir, @pfx);

CREATE TABLE t.rr (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.rr'', ''created_at'', ''time'', ''1 day'', 5)', 'create_parent');
INSERT INTO t.rr VALUES (1, '2026-11-10 08:00:00', 'a'), (2, '2026-11-10 09:00:00', NULL), (3, '2026-11-11 08:00:00', 'b');
UPDATE partman.part_config SET export_target = @tgt WHERE table_name = 'rr';
CALL partman.export_partition('t.rr', 'p20261110', NULL);
CALL tap.query_is('SELECT status FROM partman.part_export WHERE partition_name = ''p20261110''', 'verified', 'setup: a verified csv export');
SET @n_tab = (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't');

-- ---- 1. the manifest -----------------------------------------------------------------------------------
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261111'', ''{"allow_live": true}'')',
                   '^partman: no verified export of p20261111 in part_export$', 'no manifest row: refused');
INSERT INTO partman.part_export (parent_schema, parent_table, partition_name, target_uri, format, rows_table, rows_exported, status, error, finished_at)
VALUES ('t', 'rr', 'p20261111', CONCAT(@dir, @pfx, '_p20261111.csv'), 'csv', 1, NULL, 'failed', 'x', NOW());
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261111'', ''{"allow_live": true}'')',
                   '^partman: no verified export of p20261111 in part_export$', 'a failed manifest row does not count');
UPDATE partman.part_export SET status = 'exported' WHERE partition_name = 'p20261111';
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261111'', ''{"allow_live": true}'')',
                   '^partman: no verified export of p20261111 in part_export$', 'a started (exported) manifest row does not count');
DELETE FROM partman.part_export WHERE partition_name = 'p20261111';
INSERT INTO partman.part_export (parent_schema, parent_table, partition_name, target_uri, format, rows_table, rows_exported, status, finished_at)
VALUES ('t', 'rr', 'p20261111', 's3://bucket/p20261111.parquet', 'parquet', 1, 1, 'verified', NOW());
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261111'', ''{"allow_live": true}'')',
                   '^partman: parquet cannot be restored by the server, read it with DuckDB$', 'parquet: refused with the way out');
UPDATE partman.part_export SET format = 'orc' WHERE partition_name = 'p20261111';
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261111'', ''{"allow_live": true}'')',
                   '^partman: format orc cannot be restored by the server', 'another format: refused');
DELETE FROM partman.part_export WHERE partition_name = 'p20261111';

-- ---- 2. live partition, existing table --------------------------------------------------------------------
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', NULL)',
                   '^partman: partition p20261110 still exists in rr: pass allow_live$', 'the partition is still in the managed table: refused');
ALTER TABLE t.rr DROP PARTITION p20261110;
CREATE TABLE t.rr_p20261110 (x INT);
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', NULL)',
                   '^partman: table t.rr_p20261110 already exists: pass replace$', 'an existing archive table: refused without replace');
CALL tap.query_is('SELECT GROUP_CONCAT(COLUMN_NAME) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''rr_p20261110''',
                  'x', 'the existing table is untouched');
DROP TABLE t.rr_p20261110;

-- ---- 3. options -----------------------------------------------------------------------------------------------
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"bogus": 1}'')', '^partman: ', 'unknown option key');
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"replace": "maybe"}'')', '^partman: option replace must be', 'replace must be a boolean');
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"allow_live": 7}'')', '^partman: option allow_live must be', 'allow_live must be a boolean');
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"target": 5}'')', '^partman: option target must be a string$', 'target must be a string');
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"target": "/tmp/x"}'')',
                   '^partman: target must be s3-<region>://bucket/prefix or file:///dir/prefix$', 'target must be s3 or file:///');
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"restore_schema": 5}'')', '^partman: option restore_schema must be a string$', 'restore_schema must be a string');
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"restore_schema": "no_such_schema"}'')',
                   '^partman: schema no_such_schema does not exist$', 'restore_schema must exist');
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"verify": true, "dry_run": true}'')',
                   '^partman: options verify and dry_run cannot be combined$', 'verify and dry_run together');
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"verify": true}'')',
                   '^partman: table t.rr_p20261110 does not exist: nothing to verify$', 'verify without a table');
CALL tap.throws_ok('CALL partman.restore_partition(''t.nope'', ''p20261110'', NULL)', '^partman: not managed: t.nope$', 'not managed');
CALL tap.throws_ok('CALL partman.restore_partition(''t.rr'', '''', NULL)', '^partman: partition name is required$', 'partition name is required');

-- ---- 4. dry run ---------------------------------------------------------------------------------------------
SET @file = CONCAT(@dir, @pfx, '_p20261110.csv');
CALL tap.lives_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"dry_run": true}'')', 'dry run, file target from the manifest');
SET @want = CONCAT('LOAD DATA INFILE ', QUOTE(@file), ' INTO TABLE `t`.`rr_p20261110` CHARACTER SET utf8mb4 FIELDS TERMINATED BY '','' OPTIONALLY ENCLOSED BY ''"'' LINES TERMINATED BY ''\\n''');
CALL tap.query_is('SELECT statement = @want FROM partman.partman_result', '1', 'dry run: LOAD DATA INFILE with the fields of the csv export');
CALL tap.query_is('SELECT CONCAT(action, ''/'', COALESCE(message, ''null'')) FROM partman.partman_result', 'restore/null', 'dry run: action restore, no message');
CALL tap.lives_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', JSON_OBJECT(''dry_run'', true, ''restore_schema'', ''t_archive''))', 'dry run in another schema');
CALL tap.query_is('SELECT statement LIKE ''% INTO TABLE `t_archive`.`rr_p20261110` %'' FROM partman.partman_result', '1', 'dry run: restore_schema in the statement');
CALL tap.lives_ok('CALL partman.restore_partition(''t.rr'', ''p20261110'', ''{"dry_run": true, "target": "s3-eu-west-1://bucket/prefix"}'')', 'dry run, s3 target');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'LOAD DATA FROM S3 PREFIX ''s3-eu-west-1://bucket/prefix_p20261110.part_'' INTO TABLE `t`.`rr_p20261110` CHARACTER SET utf8mb4 FIELDS TERMINATED BY '','' OPTIONALLY ENCLOSED BY ''"'' LINES TERMINATED BY ''\\n'' IGNORE 1 LINES',
                  'dry run: s3 statement skips the header line of the csv export');
-- a text export has no header and the default field format
INSERT INTO partman.part_export (parent_schema, parent_table, partition_name, target_uri, format, rows_table, rows_exported, status, finished_at)
VALUES ('t', 'rr', 'p20261111', 's3-eu-west-1://bucket/prefix_p20261111', 'text', 1, 1, 'verified', NOW());
CALL partman.restore_partition('t.rr', 'p20261111', '{"dry_run": true, "allow_live": true}');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'LOAD DATA FROM S3 PREFIX ''s3-eu-west-1://bucket/prefix_p20261111.part_'' INTO TABLE `t`.`rr_p20261111` CHARACTER SET utf8mb4',
                  'dry run: s3 text statement has no FIELDS and no IGNORE');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t''', CAST(@n_tab AS CHAR), 'nothing was created');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''restore'' AND status = ''dry_run''', '4', 'part_log: four dry_run rows');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''restore'' AND status <> ''dry_run''', '0', 'part_log: no other restore row, the refusals wrote none');
CALL tap.query_is('SELECT GET_LOCK(''partman.maintenance'', 0)', '1', 'the lock partman.maintenance is free after the refused calls');

DROP TABLE IF EXISTS t.rr;
CALL tap.finish();
