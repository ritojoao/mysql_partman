-- PENDING: a target of 513+ characters or a format of 9+ characters in the JSON options fails with error 1406
-- "Data too long for column 'p_target' / 'p_format'" instead of a "partman: ..." error. _export_opts has OUT p_target
-- VARCHAR(512) and OUT p_format VARCHAR(8): the SET from the option overflows the OUT parameter before the
-- CHAR_LENGTH(p_target) > 512 and format checks can run (export_partition and record_export, MySQL 8.4 and MariaDB 11.4).
CALL tap.plan(7);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
TRUNCATE partman.part_export;
CREATE TABLE t.events (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 3)', 'create_parent');
SET @sql = CONCAT('CALL partman.export_partition(''t.events'', ''p20261110'', JSON_OBJECT(''target'', ''file:///', REPEAT('a', 505), '''))');
CALL tap.query_is('SELECT CHAR_LENGTH(CONCAT(''file:///'', REPEAT(''a'', 505)))', '513', 'the long target has 513 characters');
CALL tap.throws_ok(@sql, '^partman: target is longer than 512 characters$', 'export_partition: target of 513 characters is refused');
SET @sql = CONCAT('CALL partman.record_export(''t.events'', ''p20261110'', JSON_OBJECT(''rows'', 0, ''format'', ''parquet'', ''target'', ''s3://', REPEAT('a', 508), '''))');
CALL tap.throws_ok(@sql, '^partman: target is longer than 512 characters$', 'record_export: target of 513 characters is refused');
CALL tap.throws_ok('CALL partman.export_partition(''t.events'', ''p20261110'', ''{"target": "file:///tmp/x", "format": "abcdefghi"}'')',
                   '^partman: format must be csv or text$', 'export_partition: format of 9 characters is refused');
CALL tap.throws_ok('CALL partman.record_export(''t.events'', ''p20261110'', ''{"rows": 0, "target": "s3://b/x", "format": "abcdefghi"}'')',
                   '^partman: format must be 1 to 8 lower case letters or digits$', 'record_export: format of 9 characters is refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export', '0', 'no manifest row written');
CALL tap.finish();
