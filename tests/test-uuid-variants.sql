-- option uuid "v1" on BINARY(16) (UUID_TO_BIN(UUID(), 1), time-swapped) and "v7" on CHAR/VARCHAR(36) (lowercase
-- text). RANGE COLUMNS bounds are the smallest value of the boundary instant (UTC). Bounds, rows in the right
-- partition, maintenance, the refusals, the dump and the UTC clock.
CALL tap.plan(17);
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
DROP DATABASE IF EXISTS tuu;
CREATE DATABASE tuu;

-- v1, time-swapped: '1' + 15 hex digits of the 100 ns count since 1582-10-15 + 16 more hex digits
CREATE TABLE tuu.v1 (id BINARY(16) NOT NULL, v INT, PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.create_partition(''tuu.v1'', ''id'', ''1 day'', ''{"premake": 2, "uuid": "v1", "infinite_time_partitions": true}'')', 'v1: create_partition');
CALL tap.has_partition('tuu', 'v1', 'p20261110', 'v1: the current day');
-- information_schema renders a BINARY literal as _binary 0x... or 0x... depending on the server version
CALL tap.query_is('SELECT UPPER(REGEXP_REPLACE(PARTITION_DESCRIPTION, ''^(_binary )?(0[xX]|[xX]'''')|''''$'', '''')) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tuu'' AND TABLE_NAME = ''v1'' AND PARTITION_NAME = ''p20261110''',
                  CONCAT('1', LPAD(HEX((UNIX_TIMESTAMP('2026-11-11 00:00:00') + 12219292800) * 10000000), 15, '0'), REPEAT('0', 16)),
                  'v1: bound of p20261110 is the smallest UUID of 2026-11-11 00:00:00 UTC');

-- rows built by hand (UUID() uses the real clock, not SET timestamp)
INSERT INTO tuu.v1 VALUES (UNHEX(CONCAT('1', LPAD(HEX((UNIX_TIMESTAMP('2026-11-10 13:00:00') + 12219292800) * 10000000), 15, '0'), '8000000000000001')), 1);
INSERT INTO tuu.v1 VALUES (UNHEX(CONCAT('1', LPAD(HEX((UNIX_TIMESTAMP('2026-11-11 00:00:00') + 12219292800) * 10000000), 15, '0'), '8000000000000002')), 2);
CALL tap.partition_rows_is('tuu', 'v1', 'p20261110', 1, 'v1: a row of 13:00 lands in its day');
CALL tap.partition_rows_is('tuu', 'v1', 'p20261111', 1, 'v1: the first instant of the next day goes to the next day');

CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'v1: maintenance ten days later');
CALL tap.has_partition('tuu', 'v1', 'p20261122', 'v1: premake follows the clock');

-- v7 text, lowercase canonical
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE tuu.t7 (id CHAR(36) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci NOT NULL, v INT, PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.create_partition(''tuu.t7'', ''id'', ''1 day'', ''{"premake": 2, "uuid": "v7"}'')', 'v7 text: create_partition');
SET @x = LPAD(LOWER(HEX(UNIX_TIMESTAMP('2026-11-11 00:00:00') * 1000)), 12, '0');
CALL tap.query_is('SELECT PARTITION_DESCRIPTION FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tuu'' AND TABLE_NAME = ''t7'' AND PARTITION_NAME = ''p20261110''',
                  QUOTE(CONCAT(SUBSTRING(@x, 1, 8), '-', SUBSTRING(@x, 9, 4), '-0000-0000-000000000000')),
                  'v7 text: bound of p20261110 is the smallest string of 2026-11-11 00:00:00 UTC');
SET @x = LPAD(LOWER(HEX(UNIX_TIMESTAMP('2026-11-10 13:00:00') * 1000)), 12, '0');
INSERT INTO tuu.t7 VALUES (CONCAT(SUBSTRING(@x, 1, 8), '-', SUBSTRING(@x, 9, 4), '-7000-8000-000000000001'), 1);
CALL tap.partition_rows_is('tuu', 't7', 'p20261110', 1, 'v7 text: a string of 13:00 lands in its day');

-- refusals
CREATE TABLE tuu.r1 (id BINARY(16) NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_partition(''tuu.r1'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v4"}'')',
                   '^partman: option uuid must be "v7" or "v1"', 'uuid v4 is refused');
CREATE TABLE tuu.r2 (id CHAR(36) NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_partition(''tuu.r2'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v1"}'')',
                   '^partman: uuid v1 is only supported as BINARY\\(16\\)', 'v1 on a text column');
CREATE TABLE tuu.r3 (id CHAR(36) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_partition(''tuu.r3'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v7"}'')',
                   '^partman: uuid v7 on a text column needs a case-insensitive collation', 'v7 text on a binary collation');
CREATE TABLE tuu.r4 (id CHAR(32) NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_partition(''tuu.r4'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v7"}'')',
                   '^partman: option uuid needs a BINARY\\(16\\) column or a CHAR/VARCHAR of 36', 'v7 on CHAR(32)');
-- an unswapped v1 (UUID_TO_BIN(UUID())) has the version nibble at hex position 13, not 1
CREATE TABLE tuu.r5 (id BINARY(16) NOT NULL, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS (id) (
    PARTITION p20261111 VALUES LESS THAN (_binary 0x1F000000000000000000000000000000),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO tuu.r5 VALUES (UNHEX('6CCD780CBABA11EE8B8E0242AC110002'));
CALL tap.skip_mariadb(1, 'create_partition refuses the control column first (uuid7 control columns are not supported on this server version)');
CALL tap.throws_ok('CALL partman.create_partition(''tuu.r5'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v1"}'')',
                   '^partman: rows do not look like UUID_TO_BIN\\(UUID\\(\\), 1\\)', 'v1 adoption of an unswapped table');

-- dump
CALL partman.dump_partitioned_table_definition('tuu.v1');
CALL tap.query_is('SELECT statement LIKE ''%"uuid": "v1"%'' FROM partman.partman_result WHERE kind = ''create_partition''', '1', 'dump: uuid v1 option');

-- the clock of these tables is UTC, whatever the session time zone
SET SESSION time_zone = '+05:00';
CALL tap.query_is('SELECT CONCAT_WS(''|'', partman._time_now(''range_columns_uuid1''), partman._time_now(''range_columns_uuid7_text''))',
                  '2026-11-10 12:00:00|2026-11-10 12:00:00', '_time_now is UTC for v1 and v7 text');
SET SESSION time_zone = '+00:00';

CALL partman.config_cleanup('tuu.v1');
CALL partman.config_cleanup('tuu.t7');
DROP DATABASE tuu;
SET SESSION time_zone = SYSTEM;
CALL tap.finish();
