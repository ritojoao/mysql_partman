-- The Zabbix steps of docs/migrate_to_partman.md: a history table partitioned by RANGE (clock) on a signed INT, with
-- Zabbix partition names and no pmax. The two refusals the guide names (signed INT for epoch seconds, then RANGE
-- (clock)), the rebuild to INT UNSIGNED and RANGE COLUMNS(clock), adoption with the guide's create_partition call,
-- old names kept, premake by ADD PARTITION, an insert past the last bound refused, retention without archive tables.
-- Plan: 15 assertions.
CALL tap.plan(15);
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
DELETE FROM partman.part_config WHERE table_schema = 'tz';
DROP DATABASE IF EXISTS tz;
CREATE DATABASE tz;

-- Zabbix layout: RANGE (clock), clock a signed INT, one partition per day named pYYYY_MM_DD, no MAXVALUE partition.
-- Bounds: 2026-11-10, 2026-11-11, 2026-11-12 00:00 UTC.
CREATE TABLE tz.history (itemid BIGINT UNSIGNED NOT NULL, clock INT NOT NULL DEFAULT 0, value DOUBLE NOT NULL DEFAULT 0,
  ns INT NOT NULL DEFAULT 0, PRIMARY KEY (itemid, clock, ns))
  PARTITION BY RANGE (clock) (
    PARTITION p2026_11_09 VALUES LESS THAN (1794268800),
    PARTITION p2026_11_10 VALUES LESS THAN (1794355200),
    PARTITION p2026_11_11 VALUES LESS THAN (1794441600));
INSERT INTO tz.history VALUES (1, 1794300000, 1.5, 0);

-- the epoch fit check comes first: a signed INT ends in 2038
CALL tap.throws_ok('CALL partman.create_partition(''tz.history'', ''clock'', ''1 day'', ''{"epoch": "seconds", "pmax": false, "premake": 7, "retention": "30 day", "retention_keep_table": false}'')',
                   '^partman: option epoch: seconds values up to the year 2100', 'signed INT clock is refused for epoch seconds');

-- INT UNSIGNED fits; RANGE (clock) is still refused
ALTER TABLE tz.history MODIFY clock INT UNSIGNED NOT NULL DEFAULT 0;
CALL tap.throws_ok('CALL partman.create_partition(''tz.history'', ''clock'', ''1 day'', ''{"epoch": "seconds", "pmax": false, "premake": 7, "retention": "30 day", "retention_keep_table": false}'')',
                   '^partman: table must be partitioned by RANGE COLUMNS', 'RANGE (clock) is refused');

-- rebuild to RANGE COLUMNS(clock) with the same bounds and names, then the guide's call
ALTER TABLE tz.history PARTITION BY RANGE COLUMNS (clock) (
    PARTITION p2026_11_09 VALUES LESS THAN (1794268800),
    PARTITION p2026_11_10 VALUES LESS THAN (1794355200),
    PARTITION p2026_11_11 VALUES LESS THAN (1794441600));
CALL tap.lives_ok('CALL partman.create_partition(''tz.history'', ''clock'', ''1 day'', ''{"epoch": "seconds", "pmax": false, "premake": 7, "retention": "30 day", "retention_keep_table": false}'')',
                  'adoption with the call of the guide');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_method, epoch, has_pmax, retention, retention_keep_table) FROM partman.part_config WHERE table_schema = ''tz'' AND table_name = ''history''',
                  'range_int_epoch|seconds|0|30 day|0', 'part_config: range_int_epoch, seconds, no pmax, retention 30 day, no archive');
CALL tap.partitions_are('tz', 'history', 'p2026_11_09,p2026_11_10,p2026_11_11,p20261112,p20261113,p20261114,p20261115,p20261116,p20261117',
                        'Zabbix names kept, premade partitions use the partman names');
CALL tap.partition_bound_is('tz', 'history', 'p2026_11_11', '1794441600', 'old bound unchanged (2026-11-12 00:00 UTC)');
CALL tap.partition_bound_is('tz', 'history', 'p20261117', '1794960000', 'last premade bound (2026-11-18 00:00 UTC)');
CALL tap.partition_rows_is('tz', 'history', 'p2026_11_10', 1, 'the row survived the rebuild in its partition');
CALL tap.throws_ok('INSERT INTO tz.history VALUES (1, 1794960000, 2.5, 0)', 'no partition for value', 'an insert past the last bound fails');

-- a month later: premake by ADD PARTITION, retention drops the partitions older than 30 days, no archive table
CALL tap.set_now('2026-12-11 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance a month later');
CALL tap.hasnt_partition('tz', 'history', 'p2026_11_09', 'retention: p2026_11_09 dropped');
CALL tap.hasnt_partition('tz', 'history', 'p2026_11_10', 'retention: p2026_11_10 dropped');
CALL tap.has_partition('tz', 'history', 'p2026_11_11', 'retention: p2026_11_11 (ends 2026-11-12) kept');
CALL tap.has_partition('tz', 'history', 'p20261218', 'premake: seven days ahead of 2026-12-11');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''tz'' AND TABLE_NAME <> ''history''',
                  '0', 'retention_keep_table false: no archive table');

CALL tap.set_now('2026-11-10 12:00:00');
DELETE FROM partman.part_config WHERE table_schema = 'tz';
DROP DATABASE IF EXISTS tz;
SET SESSION time_zone = SYSTEM;
CALL tap.finish();
