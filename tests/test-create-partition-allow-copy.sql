-- create_partition option allow_copy: a table with rows is partitioned only on request, by one blocking copy,
-- and the partitions it gets cover the rows
CALL tap.plan(37);
CALL tap.set_now('2026-11-10 12:00:00');

-- refused by default, nothing changes
CREATE TABLE t.d (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
INSERT INTO t.d VALUES (1, '2026-11-01 08:00:00'), (2, '2026-11-05 09:00:00'), (3, '2026-11-12 10:00:00');
CALL tap.throws_ok('CALL partman.create_partition(''t.d'', ''created_at'', ''1 day'', ''{"premake": 2}'')',
                   '^partman: table is not empty; option allow_copy accepts one blocking table copy', 'rows and no allow_copy');
CALL tap.throws_ok('CALL partman.create_partition(''t.d'', ''created_at'', ''1 day'', ''{"allow_copy": false}'')',
                   '^partman: table is not empty; option allow_copy', 'allow_copy false');
CALL tap.throws_ok('CALL partman.create_parent(''t.d'', ''created_at'', ''time'', ''1 day'', 2)',
                   '^partman: table is not empty', 'create_parent has no allow_copy');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''d'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'still not partitioned');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config', '0', 'no config row');

-- accepted: from the day of the oldest row through premake days past the newest one
CALL tap.lives_ok('CALL partman.create_partition(''t.d'', ''created_at'', ''1 day'', ''{"premake": 2, "allow_copy": true}'')', 'allow_copy');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '3', 'rows kept');
CALL tap.partition_count_is('t', 'd', 15, '14 daily partitions and pmax');
CALL tap.has_partition('t', 'd', 'p20261101', 'first partition holds the oldest row day');
CALL tap.has_partition('t', 'd', 'p20261114', 'last partition: newest row day + premake');
CALL tap.hasnt_partition('t', 'd', 'p20261115', 'and no more');
CALL tap.partition_rows_is('t', 'd', 'p20261101', 1, 'row of 11-01');
CALL tap.partition_rows_is('t', 'd', 'p20261112', 1, 'row of 11-12, a day after "today"');
CALL tap.partition_rows_is('t', 'd', 'pmax', 0, 'nothing in pmax');
CALL tap.query_is('SELECT partition_method FROM partman.part_config WHERE table_name = ''d''', 'range_columns', 'registered');

-- a start_partition later than the oldest row: that row falls into the first partition
CREATE TABLE t.s (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
INSERT INTO t.s VALUES (1, '2026-10-01 08:00:00'), (2, '2026-11-09 09:00:00');
CALL partman.create_partition('t.s', 'created_at', '1 day', '{"premake": 1, "allow_copy": true, "start_partition": "2026-11-08"}');
CALL tap.has_partition('t', 's', 'p20261108', 'start_partition wins over the oldest row');
CALL tap.hasnt_partition('t', 's', 'p20261001', 'no partition for the oldest row');
CALL tap.partition_rows_is('t', 's', 'p20261108', 1, 'the old row in the first partition');
CALL tap.partition_rows_is('t', 's', 'pmax', 0, 'pmax empty');

-- id partitions
CREATE TABLE t.i (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.i (id) VALUES (1500), (2100), (7300);
CALL partman.create_partition('t.i', 'id', '1000', '{"premake": 2, "allow_copy": true}');
CALL tap.partitions_are('t', 'i', 'p1000,p2000,p3000,p4000,p5000,p6000,p7000,p8000,p9000,pmax', 'from the id of the oldest row through premake past the newest');
CALL tap.partition_rows_is('t', 'i', 'p7000', 1, 'row 7300');
CALL tap.partition_rows_is('t', 'i', 'pmax', 0, 'pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.i', '3', 'id rows kept');

-- TIMESTAMP
SET @old_tz = @@SESSION.time_zone;
SET SESSION time_zone = '+00:00';
CREATE TABLE t.ts (id BIGINT NOT NULL, ts TIMESTAMP NOT NULL, PRIMARY KEY (id, ts));
INSERT INTO t.ts VALUES (1, '2026-11-02 10:00:00'), (2, '2026-11-11 10:00:00');
CALL partman.create_partition('t.ts', 'ts', '1 day', '{"premake": 1, "allow_copy": true}');
CALL tap.has_partition('t', 'ts', 'p20261102', 'TIMESTAMP: first partition');
CALL tap.has_partition('t', 'ts', 'p20261112', 'TIMESTAMP: through premake past the newest');
CALL tap.partition_rows_is('t', 'ts', 'pmax', 0, 'TIMESTAMP: pmax empty');
SET SESSION time_zone = @old_tz;

-- integer epoch (seconds)
CREATE TABLE t.ep (id BIGINT NOT NULL, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
INSERT INTO t.ep VALUES (1, TIMESTAMPDIFF(SECOND, '1970-01-01 00:00:00', '2026-11-03 10:00:00')), (2, 1793000000);
CALL partman.create_partition('t.ep', 'ts', '1 day', '{"premake": 1, "allow_copy": true, "epoch": "seconds"}');
CALL tap.partition_rows_is('t', 'ep', 'pmax', 0, 'epoch: pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.ep', '2', 'epoch rows kept');

-- the 8191 limit protects against a copy that would need thousands of partitions
CREATE TABLE t.old (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
INSERT INTO t.old VALUES (1, '1990-01-01 00:00:00');
CALL tap.throws_ok('CALL partman.create_partition(''t.old'', ''created_at'', ''1 day'', ''{"allow_copy": true}'')',
                   '^partman: more than 8191 partitions would be created', 'too many partitions');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''old''', '0', 'no config row after the refusal');
CALL tap.lives_ok('CALL partman.create_partition(''t.old'', ''created_at'', ''1 year'', ''{"allow_copy": true}'')', 'a yearly interval fits');
CALL tap.partition_rows_is('t', 'old', 'p1990', 1, 'old row in its year');

-- empty tables are unchanged by the option
CREATE TABLE t.e (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.e', 'created_at', '1 day', '{"allow_copy": true, "premake": 2}');
CALL tap.has_partition('t', 'e', 'p20261110', 'empty table: first partition is today');
CALL tap.partition_count_is('t', 'e', 4, 'empty table: premake + 1 partitions and pmax');

-- the copy is one logged ALTER
CALL tap.log_count_is('t.d', 'create_parent', 'ok', 1, 'one statement logged');

-- without pmax the rows still fit
CREATE TABLE t.np (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
INSERT INTO t.np VALUES (1, '2026-11-08 08:00:00'), (2, '2026-11-13 08:00:00');
CALL partman.create_partition('t.np', 'created_at', '1 day', '{"allow_copy": true, "premake": 1, "pmax": false}');
CALL tap.hasnt_partition('t', 'np', 'pmax', 'no pmax');
CALL tap.query_is('SELECT COUNT(*) FROM t.np', '2', 'rows kept without pmax');

CALL tap.finish();
