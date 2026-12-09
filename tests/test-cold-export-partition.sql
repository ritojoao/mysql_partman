-- cold tier: export_partition (docs/design_tiered_storage.md). file:/// csv and text with the file and the manifest checked,
-- dry run (s3 statement text and file:///, nothing written), failures (s3 on a server without it, a directory that does not
-- exist or is not allowed, an existing file) and the option errors. The directory is the secure_file_priv directory of the
-- server, /tmp/ when the server has no restriction (MariaDB default).
CALL tap.plan(106);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
TRUNCATE partman.part_export;
SET SESSION group_concat_max_len = 1000000;

SET @dir = COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/');
SET @dir = IF(RIGHT(@dir, 1) = '/', @dir, CONCAT(@dir, '/'));
SET @pfx = CONCAT('mpmcold_', SUBSTRING(REPLACE(UUID(), '-', ''), 1, 12));
SET @pfx2 = CONCAT('mpmcold_', SUBSTRING(REPLACE(UUID(), '-', ''), 1, 12));
SET @tgt = CONCAT('file://', @dir, @pfx);
SET @tgt2 = CONCAT('file://', @dir, @pfx2);

CREATE TABLE t.events (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 5)', 'create_parent');
INSERT INTO t.events VALUES
  (1, '2026-11-10 08:00:00', 'a,b'), (2, '2026-11-10 09:00:00', NULL),
  (3, '2026-11-11 08:00:00', 'x'), (4, '2026-11-11 09:00:00', NULL), (5, '2026-11-11 10:00:00', 'y z'),
  (6, '2026-11-12 08:00:00', 'z'),
  (8, '2026-11-13 08:00:00', 'p'), (9, '2026-11-13 09:00:00', 'q'),
  (7, '2026-11-14 08:00:00', 'e'),
  (10, '2026-11-15 08:00:00', 'f');
UPDATE partman.part_config SET export_target = @tgt WHERE table_name = 'events';

-- state of the manifest outside one partition, to see that nothing else changes
CREATE FUNCTION t.snap(p_except VARCHAR(64)) RETURNS CHAR(64) READS SQL DATA
  RETURN (SELECT SHA2(GROUP_CONCAT(CONCAT_WS('|', id, partition_name, format, status, COALESCE(rows_table, 'n'),
                                            COALESCE(rows_exported, 'n'), COALESCE(target_uri, 'n'),
                                            COALESCE(error, 'n'), started_at, COALESCE(finished_at, 'n')) ORDER BY id), 256)
            FROM partman.part_export WHERE partition_name <> p_except);

-- ---- 1. csv, live partition, target and format from part_config ---------------------------------------
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export', '0', 'manifest starts empty');
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261110'', NULL)', 'csv export, defaults from part_config');
CALL tap.query_is('SELECT message FROM partman.partman_result', 'verified', 'result message is verified');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'one result row');
CALL tap.query_is('SELECT action FROM partman.partman_result', 'export', 'result action is export');
CALL tap.query_is('SELECT statement LIKE ''SELECT * FROM `t`.`events` PARTITION (`p20261110`) INTO OUTFILE %'' FROM partman.partman_result',
                  '1', 'a live partition is the source');
SET @file = CONCAT(@dir, @pfx, '_p20261110.csv');
SET @want = CONCAT('1,"2026-11-10 08:00:00","a,b"', CHAR(10), '2,"2026-11-10 09:00:00",\\N', CHAR(10));
CALL tap.query_is('SELECT LOAD_FILE(@file) = @want', '1', 'the file holds the two rows, csv, no header, NULL as \\N');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE partition_name = ''p20261110'' AND format = ''csv''',
                  'verified', 'manifest: verified');
CALL tap.query_is('SELECT CONCAT(rows_table, ''/'', rows_exported) FROM partman.part_export WHERE partition_name = ''p20261110''',
                  '2/2', 'manifest: rows_table = rows_exported = 2');
CALL tap.query_is('SELECT target_uri = @file FROM partman.part_export WHERE partition_name = ''p20261110''', '1',
                  'manifest: target_uri is the file written');
CALL tap.query_is('SELECT CONCAT(parent_schema, ''.'', parent_table) FROM partman.part_export WHERE partition_name = ''p20261110''',
                  't.events', 'manifest: parent table');
CALL tap.query_is('SELECT archive_table IS NULL AND archive_schema IS NULL FROM partman.part_export WHERE partition_name = ''p20261110''',
                  '1', 'manifest: no archive table for a live partition');
CALL tap.query_is('SELECT error IS NULL AND finished_at IS NOT NULL AND started_at IS NOT NULL FROM partman.part_export WHERE partition_name = ''p20261110''',
                  '1', 'manifest: no error, started_at and finished_at set');
CALL tap.log_count_is('t.events', 'export', 'ok', 1, 'part_log: one export ok row');
CALL tap.query_is('SELECT message FROM partman.part_log WHERE action = ''export'' AND status = ''ok''',
                  CONCAT('verified: 2 rows to ', @file), 'part_log: message names the rows and the file');
CALL tap.query_is('SELECT statement LIKE ''%INTO OUTFILE%'' FROM partman.part_log WHERE action = ''export'' AND status = ''ok''',
                  '1', 'part_log: statement kept');
CALL tap.has_partition('t', 'events', 'p20261110', 'export_partition does not drop the partition');
CALL tap.partition_rows_is('t', 'events', 'p20261110', 2, 'and keeps its rows');

-- ---- 2. text, option format ------------------------------------------------------------------------
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261111'', ''{"format": "text"}'')', 'text export');
CALL tap.query_is('SELECT message FROM partman.partman_result', 'verified', 'text: verified');
SET @file = CONCAT(@dir, @pfx, '_p20261111.txt');
SET @want = CONCAT('3', CHAR(9), '2026-11-11 08:00:00', CHAR(9), 'x', CHAR(10),
                   '4', CHAR(9), '2026-11-11 09:00:00', CHAR(9), '\\N', CHAR(10),
                   '5', CHAR(9), '2026-11-11 10:00:00', CHAR(9), 'y z', CHAR(10));
CALL tap.query_is('SELECT LOAD_FILE(@file) = @want', '1', 'text: tab separated file with the three rows');
CALL tap.query_is('SELECT CONCAT(status, '' '', rows_table, ''/'', rows_exported, '' '', format) FROM partman.part_export WHERE partition_name = ''p20261111''',
                  'verified 3/3 text', 'text: manifest verified 3/3');
CALL tap.query_is('SELECT target_uri = @file FROM partman.part_export WHERE partition_name = ''p20261111''', '1',
                  'text: target_uri ends in .txt');
CALL tap.query_is('SELECT statement NOT LIKE ''%FIELDS%'' FROM partman.partman_result', '1', 'text: no FIELDS clause');
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261111'', ''{"format": "CSV"}'')', 'format name is case insensitive');
CALL tap.query_is('SELECT GROUP_CONCAT(format ORDER BY format) FROM partman.part_export WHERE partition_name = ''p20261111''',
                  'csv,text', 'one manifest row per partition and format');
SET @file = CONCAT(@dir, @pfx, '_p20261111.csv');
SET @want = CONCAT('3,"2026-11-11 08:00:00","x"', CHAR(10), '4,"2026-11-11 09:00:00",\\N', CHAR(10),
                   '5,"2026-11-11 10:00:00","y z"', CHAR(10));
CALL tap.query_is('SELECT LOAD_FILE(@file) = @want', '1', 'the csv file of the same partition is separate from the text file');
CALL tap.log_count_is('t.events', 'export', 'ok', 3, 'part_log: three export ok rows');

-- ---- 3. option target overrides the table setting ---------------------------------------------------
SET @sql = CONCAT('CALL partman.export_partition(''t.events'', ''p20261112'', JSON_OBJECT(''target'', ''', @tgt2, '''))');
CALL tap.lives_ok(@sql, 'export with option target');
SET @file = CONCAT(@dir, @pfx2, '_p20261112.csv');
CALL tap.query_is('SELECT LOAD_FILE(@file) = CONCAT(''6,"2026-11-12 08:00:00","z"'', CHAR(10))', '1', 'the file is written under the option target');
CALL tap.query_is('SELECT target_uri = @file FROM partman.part_export WHERE partition_name = ''p20261112''', '1', 'manifest has the option target');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pfx, ''_p20261112.csv'')) IS NULL', '1', 'nothing under the table setting');

-- ---- 4. an archive table is the source when it exists -----------------------------------------------
CREATE TABLE t.events_p20261113 LIKE t.events;
ALTER TABLE t.events_p20261113 REMOVE PARTITIONING;
INSERT INTO t.events_p20261113 SELECT * FROM t.events PARTITION (p20261113);
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261113'', NULL)', 'export of a partition with an archive table');
CALL tap.query_is('SELECT statement LIKE ''SELECT * FROM `t`.`events_p20261113` INTO OUTFILE %'' FROM partman.partman_result', '1',
                  'the archive table is the source');
CALL tap.query_is('SELECT CONCAT(archive_schema, ''.'', archive_table, '' '', rows_table, ''/'', rows_exported, '' '', status) FROM partman.part_export WHERE partition_name = ''p20261113''',
                  't.events_p20261113 2/2 verified', 'manifest names the archive table');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261113', '2', 'the archive table is untouched');

-- ---- 5. dry run ---------------------------------------------------------------------------------------
SET @n_exp = (SELECT COUNT(*) FROM partman.part_export);
SET @h = t.snap('none');
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"dry_run": true, "target": "s3-eu-west-1://bucket/prefix"}'')',
                  'dry run, s3 target');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'SELECT * FROM `t`.`events` PARTITION (`p20261114`) INTO OUTFILE S3 ''s3-eu-west-1://bucket/prefix_p20261114'' FORMAT CSV HEADER',
                  's3 dry run: csv statement');
CALL tap.query_is('SELECT message IS NULL AND action = ''export'' FROM partman.partman_result', '1', 's3 dry run: message NULL');
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"dry_run": true, "format": "text", "target": "s3-eu-west-1://bucket/prefix"}'')',
                  'dry run, s3 text');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'SELECT * FROM `t`.`events` PARTITION (`p20261114`) INTO OUTFILE S3 ''s3-eu-west-1://bucket/prefix_p20261114'' FORMAT TEXT',
                  's3 dry run: text statement');
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"dry_run": true, "overwrite": true, "target": "s3-eu-west-1://bucket/prefix"}'')',
                  'dry run, s3 overwrite');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'SELECT * FROM `t`.`events` PARTITION (`p20261114`) INTO OUTFILE S3 ''s3-eu-west-1://bucket/prefix_p20261114'' FORMAT CSV HEADER OVERWRITE ON',
                  's3 dry run: OVERWRITE ON');
SET @sql = CONCAT('CALL partman.export_partition(''t.events'', ''p20261114'', JSON_OBJECT(''dry_run'', TRUE, ''target'', ''', @tgt2, '''))');
CALL tap.lives_ok(@sql, 'dry run, file target');
SET @want = CONCAT('SELECT * FROM `t`.`events` PARTITION (`p20261114`) INTO OUTFILE ''', @dir, @pfx2,
                   '_p20261114.csv'' FIELDS TERMINATED BY '','' OPTIONALLY ENCLOSED BY ''"'' LINES TERMINATED BY ''\\n''');
CALL tap.query_is('SELECT statement = @want FROM partman.partman_result', '1', 'file dry run: INTO OUTFILE statement');
SET @sql = CONCAT('CALL partman.export_partition(''t.events'', ''p20261114'', JSON_OBJECT(''dry_run'', TRUE, ''format'', ''text'', ''target'', ''', @tgt2, '''))');
CALL tap.lives_ok(@sql, 'dry run, file text');
SET @want = CONCAT('SELECT * FROM `t`.`events` PARTITION (`p20261114`) INTO OUTFILE ''', @dir, @pfx2, '_p20261114.txt''');
CALL tap.query_is('SELECT statement = @want FROM partman.partman_result', '1', 'file text dry run: no FIELDS clause, .txt');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export', @n_exp, 'dry runs: the manifest has no new row');
CALL tap.query_is('SELECT t.snap(''none'') = @h', '1', 'dry runs: the manifest is unchanged');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pfx2, ''_p20261114.csv'')) IS NULL', '1', 'dry run: no csv file on disk');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pfx2, ''_p20261114.txt'')) IS NULL', '1', 'dry run: no text file on disk');
CALL tap.log_count_is('t.events', 'export', 'dry_run', 5, 'part_log: a dry_run row per dry run');
CALL tap.partition_rows_is('t', 'events', 'p20261114', 1, 'the partition is untouched');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261110'', ''{"dry_run": true}'')',
                   'partman: manifest row exists for p20261110 \\(csv, verified\\): pass overwrite',
                   'a dry run of an exported partition and format is refused without overwrite');

-- ---- 6. failures: the row is failed with the error, nothing else changes --------------------------------
CREATE TABLE t.events_p20261115 LIKE t.events;
ALTER TABLE t.events_p20261115 REMOVE PARTITIONING;
INSERT INTO t.events_p20261115 SELECT * FROM t.events PARTITION (p20261115);
SET @h = t.snap('p20261115');
-- s3 target on a server without INTO OUTFILE S3: syntax error, errno 1064
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261115'', ''{"target": "s3-eu-west-1://bucket/prefix"}'')',
                  'export to s3 on this server is not an error of the call');
CALL tap.query_is('SELECT message REGEXP ''^p20261115 not exported: errno 1064: '' FROM partman.partman_result', '1', 'result message names the partition and carries errno 1064');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE partition_name = ''p20261115''', 'failed', 'manifest row is failed');
CALL tap.query_is('SELECT error REGEXP ''^errno 1064: '' FROM partman.part_export WHERE partition_name = ''p20261115''', '1', 'with the error');
CALL tap.query_is('SELECT rows_table = 1 AND rows_exported IS NULL AND finished_at IS NOT NULL FROM partman.part_export WHERE partition_name = ''p20261115''',
                  '1', 'rows_table counted, rows_exported NULL, finished_at set');
CALL tap.query_is('SELECT t.snap(''p20261115'') = @h', '1', 'no other manifest row changed');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261115', '1', 'the archive table is intact');
CALL tap.partition_rows_is('t', 'events', 'p20261115', 1, 'the partition is intact');
CALL tap.log_count_is('t.events', 'export', 'error', 1, 'part_log: one export error row');
CALL tap.query_is('SELECT message LIKE ''p20261115 not exported: errno 1064: %'' FROM partman.part_log WHERE action = ''export'' AND status = ''error''',
                  '1', 'part_log: error message names the partition');
-- a retry needs overwrite
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261115'', NULL)',
                   'partman: manifest row exists for p20261115 \\(csv, failed\\): pass overwrite', 'retry without overwrite is refused');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE partition_name = ''p20261115''', 'failed', 'and the row stays failed');
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261115'', ''{"overwrite": true}'')', 'retry with overwrite and a good target');
CALL tap.query_is('SELECT CONCAT(status, '' '', rows_exported, '' '', COALESCE(error, ''no error'')) FROM partman.part_export WHERE partition_name = ''p20261115''',
                  'verified 1 no error', 'the failed row is replaced by a verified one');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export WHERE partition_name = ''p20261115''', '1', 'still one row for the partition and format');
CALL tap.query_is('SELECT t.snap(''p20261115'') = @h', '1', 'retry: no other manifest row changed');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261115', '1', 'retry: the archive table is intact');

-- a directory that does not exist or that the server may not write: errno 1290 with secure_file_priv, else a file error
SET @h = t.snap('p20261112');
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261112'', ''{"overwrite": true, "target": "file:///mpm_no_such_dir/prefix"}'')',
                  'export to a directory that is not allowed is not an error of the call');
CALL tap.query_is('SELECT message REGEXP ''^p20261112 not exported: errno [0-9]+: '' FROM partman.partman_result', '1', 'result message carries the errno');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE partition_name = ''p20261112''', 'failed', 'manifest row is failed');
CALL tap.query_is('SELECT error REGEXP ''^errno [0-9]+: '' AND rows_exported IS NULL FROM partman.part_export WHERE partition_name = ''p20261112''',
                  '1', 'with the error and no rows_exported');
CALL tap.query_is('SELECT t.snap(''p20261112'') = @h', '1', 'directory error: no other manifest row changed');
CALL tap.partition_rows_is('t', 'events', 'p20261112', 1, 'directory error: the partition is intact');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pfx2, ''_p20261112.csv'')) = CONCAT(''6,"2026-11-12 08:00:00","z"'', CHAR(10))', '1',
                  'directory error: the earlier file is not touched');
CALL tap.skip_mariadb(1, 'secure_file_priv is not set here, the directory error is a file error, not errno 1290');
CALL tap.query_is('SELECT error LIKE ''errno 1290: %'' FROM partman.part_export WHERE partition_name = ''p20261112''', '1',
                  'mysql: secure_file_priv refuses the directory (errno 1290)');

-- the file already exists: errno 1086, the file keeps its content
DELETE FROM partman.part_export WHERE partition_name = 'p20261110';
SET @h = t.snap('p20261110');
CALL tap.lives_ok('CALL partman.export_partition(''t.events'', ''p20261110'', NULL)', 'export over an existing file is not an error of the call');
CALL tap.query_is('SELECT message REGEXP ''^p20261110 not exported: errno 1086: '' FROM partman.partman_result', '1', 'result message carries errno 1086');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE partition_name = ''p20261110''', 'failed', 'manifest row is failed');
CALL tap.query_is('SELECT error LIKE ''errno 1086: %already exists%'' FROM partman.part_export WHERE partition_name = ''p20261110''', '1',
                  'with the error text');
SET @file = CONCAT(@dir, @pfx, '_p20261110.csv');
SET @want = CONCAT('1,"2026-11-10 08:00:00","a,b"', CHAR(10), '2,"2026-11-10 09:00:00",\\N', CHAR(10));
CALL tap.query_is('SELECT LOAD_FILE(@file) = @want', '1', 'the existing file keeps its content');
CALL tap.query_is('SELECT t.snap(''p20261110'') = @h', '1', 'file error: no other manifest row changed');
CALL tap.partition_rows_is('t', 'events', 'p20261110', 2, 'file error: the partition is intact');

-- ---- 7. invalid options: error "partman: " and no manifest row ---------------------------------------
SET @n_exp = (SELECT COUNT(*) FROM partman.part_export);
SET @n_log = (SELECT COUNT(*) FROM partman.part_log WHERE action = 'export');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"format": "xml"}'')',
                   '^partman: format must be csv or text$', 'format xml is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"format": "parquet"}'')',
                   '^partman: format must be csv or text$', 'format parquet is refused (record_export takes it)');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"format": 1}'')',
                   '^partman: option format must be a string$', 'format that is not a string is refused');
-- a target of more than 512 characters: tests/pending/test-cold-target-too-long.sql
SET @sql = CONCAT('CALL partman.export_partition(''t.events'', ''p20261114'', JSON_OBJECT(''dry_run'', TRUE, ''target'', ''s3-eu-west-1://', REPEAT('a', 495), '''))');
CALL tap.query_is('SELECT CHAR_LENGTH(CONCAT(''s3-eu-west-1://'', REPEAT(''a'', 495)))', '510', 'the near limit target has 510 characters');
CALL tap.lives_ok(@sql, 'a target of 510 characters is accepted (dry run)');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"target": "gs://bucket/prefix"}'')',
                   '^partman: target must be s3-<region>://bucket/prefix or file:///dir/prefix$', 'target with an unknown prefix is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"target": "/var/lib/mysql-files/prefix"}'')',
                   '^partman: target must be s3-', 'a plain path is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"target": "file://relative/prefix"}'')',
                   '^partman: target must be s3-', 'file:// with a relative path is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"target": "file:///"}'')',
                   '^partman: target must be s3-', 'file:/// without a path is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"target": 5}'')',
                   '^partman: option target must be a string$', 'target that is not a string is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"bogus": 1}'')',
                   '^partman: ', 'unknown option key is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', ''{"dry_run": "maybe"}'')',
                   '^partman: ', 'bad boolean is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.nope'', ''p20261114'', NULL)', '^partman: not managed: t.nope$', 'unmanaged table is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', '''', NULL)', '^partman: partition name is required$', 'empty partition name is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p19990101'', NULL)',
                   '^partman: no archive table and no partition named p19990101$', 'unknown partition is refused');
UPDATE partman.part_config SET export_target = NULL WHERE table_name = 'events';
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261114'', NULL)',
                   '^partman: no target: pass the option target or set part_config.export_target$', 'no target at all is refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export', @n_exp, 'refused calls wrote no manifest row');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export''', CONCAT(@n_log + 1), 'refused calls wrote no export log row (only the one dry run)');
CALL tap.query_is('SELECT GET_LOCK(''partman.maintenance'', 0)', '1', 'the lock partman.maintenance is free after the refused calls');

DROP FUNCTION t.snap;
CALL tap.finish();
