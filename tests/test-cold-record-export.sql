-- cold tier: record_export, the call bin/export_parquet.sh makes after it wrote a file outside the server. The rows the
-- client reports are compared with COUNT(*) of the source: equal = verified, else failed. It exports and drops nothing.
CALL tap.plan(48);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
TRUNCATE partman.part_export;
SET SESSION group_concat_max_len = 1000000;

CREATE TABLE t.events (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 5)', 'create_parent');
INSERT INTO t.events VALUES (1, '2026-11-10 08:00:00', 'a'), (2, '2026-11-10 09:00:00', 'b'), (3, '2026-11-12 08:00:00', 'c');
CREATE TABLE t.events_p20261110 LIKE t.events;
ALTER TABLE t.events_p20261110 REMOVE PARTITIONING;
INSERT INTO t.events_p20261110 SELECT * FROM t.events PARTITION (p20261110);
CREATE TABLE t.events_p20261111 LIKE t.events;
ALTER TABLE t.events_p20261111 REMOVE PARTITIONING;
SET @n_tables = (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA IN ('t', 't_archive'));

-- ---- equal rows: verified ---------------------------------------------------------------------------
CALL tap.lives_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"format": "parquet", "rows": 2, "target": "s3://cold/events/p20261110.parquet"}'')',
                  'rows equal to the archive count');
CALL tap.query_is('SELECT message FROM partman.partman_result', 'verified', 'result message is verified');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'one result row');
CALL tap.query_is('SELECT statement IS NULL AND action = ''export'' FROM partman.partman_result', '1', 'no statement, action export');
CALL tap.query_is('SELECT CONCAT_WS(''|'', status, format, rows_table, rows_exported, target_uri, archive_schema, archive_table, error) FROM partman.part_export',
                  'verified|parquet|2|2|s3://cold/events/p20261110.parquet|t|events_p20261110', 'manifest row: verified, 2 and 2, target, archive table, no error');
CALL tap.query_is('SELECT started_at IS NOT NULL AND finished_at IS NOT NULL FROM partman.part_export', '1', 'started_at and finished_at set');
CALL tap.log_count_is('t.events', 'export', 'ok', 1, 'part_log: one export ok row');
CALL tap.query_is('SELECT message FROM partman.part_log WHERE action = ''export'' AND status = ''ok''',
                  'recorded: 2 rows of p20261110 as parquet at s3://cold/events/p20261110.parquet', 'part_log: message');

-- ---- different rows: failed ---------------------------------------------------------------------------
CALL tap.lives_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"format": "parquet", "rows": 3, "target": "s3://cold/events/p20261110.parquet"}'')',
                  'rows different from the archive count is not an error of the call');
CALL tap.query_is('SELECT message FROM partman.partman_result', 'p20261110 not verified: row count mismatch: table 2, client reported 3', 'result message names the difference');
CALL tap.query_is('SELECT CONCAT_WS(''|'', status, rows_table, rows_exported, error) FROM partman.part_export',
                  'failed|2|3|row count mismatch: table 2, client reported 3', 'manifest row: failed with both counts and the error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export', '1', 'a repeated call replaced the row of the same partition and format');
CALL tap.log_count_is('t.events', 'export', 'error', 1, 'part_log: one export error row');

-- ---- repeated call: the last report wins --------------------------------------------------------------
CALL tap.lives_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"format": "parquet", "rows": 2, "target": "s3://cold/events/p20261110.v2.parquet"}'')',
                  'the client writes the file again and reports the right count');
CALL tap.query_is('SELECT CONCAT_WS(''|'', status, rows_table, rows_exported, target_uri, COALESCE(error, ''no error'')) FROM partman.part_export',
                  'verified|2|2|s3://cold/events/p20261110.v2.parquet|no error', 'failed row replaced by a verified one, new target, error cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export', '1', 'still one row');
CALL tap.lives_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"format": "parquet", "rows": 1, "target": "s3://cold/events/p20261110.v3.parquet"}'')',
                  'a later report that is wrong');
CALL tap.query_is('SELECT CONCAT_WS(''|'', status, rows_exported, target_uri) FROM partman.part_export',
                  'failed|1|s3://cold/events/p20261110.v3.parquet', 'the later report wins: the row is failed again');
CALL tap.lives_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"format": "PARQUET", "rows": 2, "target": "s3://cold/events/p20261110.v4.parquet"}'')',
                  'format name is case insensitive');
CALL tap.query_is('SELECT CONCAT_WS(''|'', COUNT(*), MIN(status), MIN(format)) FROM partman.part_export', '1|verified|parquet', 'same row, verified, format in lower case');

-- ---- defaults from part_config and one row per format -------------------------------------------------
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"format": "orc", "rows": 2}'')',
                   '^partman: no target: pass the option target or set part_config.export_target$', 'no target in the options or in part_config is refused');
UPDATE partman.part_config SET export_target = 's3://cold/default' WHERE table_name = 'events';
CALL tap.lives_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"rows": 2}'')', 'target and format from part_config');
CALL tap.query_is('SELECT CONCAT_WS(''|'', format, target_uri, status) FROM partman.part_export WHERE format = ''csv''',
                  'csv|s3://cold/default|verified', 'manifest: default format csv and the default target');
CALL tap.query_is('SELECT GROUP_CONCAT(format ORDER BY format) FROM partman.part_export WHERE partition_name = ''p20261110''', 'csv,parquet',
                  'one row per partition and format');

-- ---- sources: the archive table wins over the partition; a live partition when there is no archive --------
CALL tap.lives_ok('CALL partman.record_export(''t.events'', ''p20261111'', ''{"format": "parquet", "rows": 0}'')', 'an empty archive table: 0 rows');
CALL tap.query_is('SELECT CONCAT_WS(''|'', status, rows_table, rows_exported, archive_table) FROM partman.part_export WHERE partition_name = ''p20261111''',
                  'verified|0|0|events_p20261111', 'verified with 0 rows, counted on the archive table');
CALL tap.lives_ok('CALL partman.record_export(''t.events'', ''p20261112'', ''{"format": "parquet", "rows": 1}'')', 'a live partition without archive table');
CALL tap.query_is('SELECT CONCAT_WS(''|'', status, rows_table, rows_exported) FROM partman.part_export WHERE partition_name = ''p20261112''',
                  'verified|1|1', 'verified, counted on the partition');
CALL tap.query_is('SELECT archive_schema IS NULL AND archive_table IS NULL FROM partman.part_export WHERE partition_name = ''p20261112''', '1',
                  'no archive table in the manifest row');
CALL tap.lives_ok('CALL partman.record_export(''t.events'', ''p20261112'', ''{"format": "parquet", "rows": 9223372036854775807}'')', 'the largest rows value');
CALL tap.query_is('SELECT CONCAT_WS(''|'', status, rows_table, rows_exported) FROM partman.part_export WHERE partition_name = ''p20261112'' AND format = ''parquet''',
                  'failed|1|9223372036854775807', 'is a mismatch, not an error');

-- ---- refusals: error "partman: ", the manifest and the tables are not touched --------------------------
SET @n_exp = (SELECT COUNT(*) FROM partman.part_export);
SET @h = (SELECT SHA2(GROUP_CONCAT(CONCAT_WS('|', id, status, rows_exported, target_uri, started_at, finished_at) ORDER BY id), 256) FROM partman.part_export);
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p20261110'', NULL)', '^partman: option rows is required$', 'NULL options are refused');
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"format": "parquet"}'')', '^partman: option rows is required$', 'rows is required');
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"rows": -1}'')', '^partman: option rows must be an integer >= 0$', 'rows -1 is refused');
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"rows": "2"}'')', '^partman: option rows must be an integer >= 0$', 'rows as a string is refused');
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"rows": 2.5}'')', '^partman: option rows must be an integer >= 0$', 'rows 2.5 is refused');
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"rows": null}'')', '^partman: option rows must be an integer >= 0$', 'rows null is refused');
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"rows": 2, "format": "par-quet"}'')',
                   '^partman: format must be 1 to 8 lower case letters or digits$', 'a format with a hyphen is refused (8 characters)');
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"rows": 2, "bogus": 1}'')', '^partman: ', 'an unknown key is refused');
CALL tap.throws_ok('CALL partman.record_export(''t.nope'', ''p20261110'', ''{"rows": 2}'')', '^partman: not managed: t.nope$', 'an unmanaged table is refused');
CALL tap.throws_ok('CALL partman.record_export(''t.events'', '''', ''{"rows": 2}'')', '^partman: partition name is required$', 'an empty partition name is refused');
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p19990101'', ''{"rows": 2}'')',
                   '^partman: no archive table and no partition named p19990101$', 'an unknown partition is refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export', @n_exp, 'refused calls added no manifest row');
CALL tap.query_is('SELECT SHA2(GROUP_CONCAT(CONCAT_WS(''|'', id, status, rows_exported, target_uri, started_at, finished_at) ORDER BY id), 256) = @h FROM partman.part_export',
                  '1', 'refused calls changed no manifest row');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA IN (''t'', ''t_archive'')', @n_tables, 'record_export dropped and created no table');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261110', '2', 'the archive rows are intact');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop''', '0', 'no export_drop row in part_log');
CALL tap.finish();
