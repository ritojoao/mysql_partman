-- create_partition option dry_run: everything is validated, nothing changes (no ALTER, no part_config row),
-- one dry_run row is logged with the statement; a table with rows needs no allow_copy; a real call works after.
CALL tap.plan(16);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
DROP DATABASE IF EXISTS tdr;
CREATE DATABASE tdr;

-- empty table
CREATE TABLE tdr.t (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_partition(''tdr.t'', ''created_at'', ''1 day'', ''{"premake": 2, "dry_run": true}'')', 'dry run, empty table');
CALL tap.is_empty('SELECT 1 FROM partman.part_config WHERE table_schema = ''tdr''', 'no config row');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tdr'' AND TABLE_NAME = ''t'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'still not partitioned');
CALL tap.log_count_is('tdr.t', 'create_parent', 'dry_run', 1, 'one dry_run row');

-- table with rows, no allow_copy
CREATE TABLE tdr.n (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
INSERT INTO tdr.n VALUES (1, '2026-11-01 08:00:00'), (2, '2026-11-05 09:00:00');
CALL tap.lives_ok('CALL partman.create_partition(''tdr.n'', ''created_at'', ''1 day'', ''{"premake": 2, "dry_run": true}'')', 'dry run, rows, no allow_copy');
CALL tap.is_empty('SELECT 1 FROM partman.part_config WHERE table_schema = ''tdr''', 'config row gone');
CALL tap.query_is('SELECT statement REGEXP ''PARTITION BY RANGE'' FROM partman.part_log WHERE table_schema = ''tdr'' AND table_name = ''n'' ORDER BY id DESC LIMIT 1',
                  '1', 'logged statement has PARTITION BY RANGE');
CALL tap.query_is('SELECT COUNT(*) FROM tdr.n', '2', 'rows untouched');

-- refusals stay
CALL tap.throws_ok('CALL partman.create_partition(''tdr.n'', ''created_at'', ''1 day'', ''{"premake": 2}'')',
                   '^partman: table is not empty; option allow_copy', 'rows, no allow_copy, no dry_run');
CALL tap.throws_ok('CALL partman.create_partition(''tdr.t'', ''created_at'', ''1 day'', ''{"dry_run": "yes"}'')',
                   'dry_run must be true or false', 'dry_run must be a boolean');
CALL tap.throws_ok('CALL partman.create_partition(''tdr.t'', ''created_at'', ''1 fortnight'', ''{"dry_run": true}'')',
                   '^partman: invalid time interval', 'bad interval with dry_run');

-- already partitioned: nothing to ALTER, nothing registered
CREATE TABLE tdr.a (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS (created_at) (PARTITION p20261110 VALUES LESS THAN ('2026-11-11'), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''tdr.a'', ''created_at'', ''1 day'', ''{"premake": 2, "dry_run": true}'')', 'dry run, adoptable table');
CALL tap.is_empty('SELECT 1 FROM partman.part_config WHERE table_schema = ''tdr''', 'adoption: no config row');
CALL tap.partitions_are('tdr', 'a', 'p20261110,pmax', 'adoption: layout unchanged');

-- a real call after a dry run
CALL tap.lives_ok('CALL partman.create_partition(''tdr.t'', ''created_at'', ''1 day'', ''{"premake": 2}'')', 'real call after the dry run');
CALL tap.has_partition('tdr', 't', 'p20261110', 'partitioned');

-- cleanup
DELETE FROM partman.part_config WHERE table_schema = 'tdr';
DROP DATABASE tdr;

CALL tap.finish();
