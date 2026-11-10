-- option datetime_string: the date part of time partition names is a DATE_FORMAT pattern. DAY with '%Y_%m_%d',
-- MONTH with '%Y_%m', HOUR with '%Y%m%d%H', the default unchanged, the refusals (coarser than the interval,
-- bad token, no %Y, not a string, id table), maintenance in the same format, part_config, dump and
-- show_partition_name.
CALL tap.plan(15);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
DROP DATABASE IF EXISTS dts;
CREATE DATABASE dts;

CREATE TABLE dts.t_day (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE dts.t_mon (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE dts.t_hr  (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE dts.t_def (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE dts.t_rej (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE dts.t_id  (id BIGINT NOT NULL, PRIMARY KEY (id));

-- names
CALL partman.create_partition('dts.t_day', 'created_at', '1 day', '{"premake": 2, "datetime_string": "%Y_%m_%d"}');
CALL tap.has_partition('dts', 't_day', 'p2026_11_10', 'DAY with %Y_%m_%d');
CALL tap.partition_bound_is('dts', 't_day', 'p2026_11_10', '''2026-11-11 00:00:00''', 'bound of the renamed partition');
CALL partman.create_partition('dts.t_mon', 'created_at', '1 month', '{"premake": 2, "datetime_string": "%Y_%m"}');
CALL tap.has_partition('dts', 't_mon', 'p2026_11', 'MONTH with %Y_%m');
CALL partman.create_partition('dts.t_hr', 'created_at', '1 hour', '{"premake": 2, "datetime_string": "%Y%m%d%H"}');
CALL tap.has_partition('dts', 't_hr', 'p2026111012', 'HOUR with %Y%m%d%H');
CALL partman.create_partition('dts.t_def', 'created_at', '1 day', '{"premake": 2}');
CALL tap.has_partition('dts', 't_def', 'p20261110', 'no option: the default name');

-- refusals
CALL tap.throws_ok('CALL partman.create_partition(''dts.t_rej'', ''created_at'', ''1 week'', ''{"premake": 1, "datetime_string": "%Y%m"}'')',
                   'datetime_string', 'WEEK with %Y%m: coarser than the interval');
CALL tap.throws_ok('CALL partman.create_partition(''dts.t_rej'', ''created_at'', ''1 day'', ''{"premake": 1, "datetime_string": "%Y-%m-%d"}'')',
                   'datetime_string', 'a token that is not allowed');
CALL tap.throws_ok('CALL partman.create_partition(''dts.t_rej'', ''created_at'', ''1 day'', ''{"premake": 1, "datetime_string": "%m%d"}'')',
                   'datetime_string', 'no %Y');
CALL tap.throws_ok('CALL partman.create_partition(''dts.t_rej'', ''created_at'', ''1 day'', ''{"premake": 1, "datetime_string": 5}'')',
                   'datetime_string', 'a number instead of a string');
CALL tap.throws_ok('CALL partman.create_partition(''dts.t_id'', ''id'', ''100'', ''{"premake": 1, "datetime_string": "%Y%m%d"}'')',
                   'datetime_string', 'id partitioning');

-- inspection and dump
CALL partman.show_partition_name('dts.t_day', '2026-11-15 05:00:00');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result', 'p2026_11_15', 'show_partition_name: the formatted name');
CALL partman.dump_partitioned_table_definition('dts.t_day');
SELECT statement INTO @dts_dump FROM partman.partman_result WHERE kind = 'create_partition';
CALL tap.matches(@dts_dump, 'datetime_string', 'dump: datetime_string option');
CALL tap.query_is('SELECT datetime_string FROM partman.part_config WHERE table_name = ''t_day''', '%Y_%m_%d', 'part_config keeps the pattern');

-- maintenance creates new partitions in the same format
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance');
CALL tap.has_partition('dts', 't_day', 'p2026_11_21', 'maintenance: new partition in the same format');

-- cleanup
DELETE FROM partman.part_config WHERE table_schema = 'dts';
DROP DATABASE dts;

CALL tap.finish();
