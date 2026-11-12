-- create_partition_time: create every partition up to the one that holds a value, by splitting pmax,
-- with the rules of maintenance (pmax empty or within pmax_repair_max_rows, max_partitions_per_run).
CALL tap.plan(30);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,p20261113,pmax', 'setup: premake 3');

CALL tap.lives_ok('CALL partman.create_partition_time(''t.events'', ''2026-11-16 08:00:00'')', 'create up to a future value');
CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,pmax',
                        'partitions through the one holding the value');
CALL tap.partition_bound_is('t', 'events', 'p20261116', '''2026-11-17 00:00:00''', 'bound of the last new partition');
CALL tap.partition_bound_is('t', 'events', 'p20261114', '''2026-11-15 00:00:00''', 'bound of the first new partition');
CALL tap.log_count_is('t.events', 'create_partition', 'ok', 1, 'one statement logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''create_partition'' AND run_id IS NULL
                    AND statement LIKE ''ALTER TABLE `t`.`events` REORGANIZE PARTITION pmax INTO (PARTITION `p20261114` VALUES LESS THAN (''''2026-11-15 00:00:00''''), %PARTITION pmax VALUES LESS THAN (MAXVALUE))''',
                  '1', 'a single REORGANIZE of pmax, outside any maintenance run');

CALL partman.create_partition_time('t.events', '2026-11-12 03:00:00');
CALL tap.partition_count_is('t', 'events', 8, 'value in an existing partition: nothing to do');
CALL tap.log_count_is('t.events', 'create_partition', NULL, 1, 'and nothing logged');

CALL partman.create_partition_time('t.events', '2026-11-17 00:00:00');
CALL tap.has_partition('t', 'events', 'p20261117', 'a value on a bound belongs to the partition that starts there');
CALL tap.partition_count_is('t', 'events', 9, 'exactly one more');

-- a row waiting in pmax is moved into the new partition
INSERT INTO t.events (created_at) VALUES ('2026-11-19 10:00:00');
CALL tap.partition_rows_is('t', 'events', 'pmax', 1, 'row in pmax');
CALL partman.create_partition_time('t.events', '2026-11-19 10:00:00');
CALL tap.partition_rows_is('t', 'events', 'p20261119', 1, 'row moved to its partition');
CALL tap.partition_rows_is('t', 'events', 'pmax', 0, 'pmax empty');

-- pmax with more rows than pmax_repair_max_rows: refused, layout untouched
UPDATE partman.part_config SET pmax_repair_max_rows = 1 WHERE table_name = 'events';
INSERT INTO t.events (created_at) VALUES ('2026-12-20 10:00:00'), ('2026-12-21 10:00:00');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.events'', ''2026-11-21 00:00:00'')',
                   '^partman: pmax holds more than pmax_repair_max_rows \\(1\\) rows', 'pmax too big to split');
CALL tap.partition_count_is('t', 'events', 11, 'nothing created');
DELETE FROM t.events WHERE created_at >= '2026-12-01';
UPDATE partman.part_config SET pmax_repair_max_rows = 100000 WHERE table_name = 'events';

-- max_partitions_per_run: clear error, nothing created
UPDATE partman.part_config SET max_partitions_per_run = 2 WHERE table_name = 'events';
CALL tap.throws_ok('CALL partman.create_partition_time(''t.events'', ''2026-11-25 00:00:00'')',
                   '^partman: [0-9]+ partitions needed, more than max_partitions_per_run \\(2\\); nothing created', 'beyond max_partitions_per_run');
CALL tap.partition_count_is('t', 'events', 11, 'still nothing created');
CALL tap.lives_ok('CALL partman.create_partition_time(''t.events'', ''2026-11-21 00:00:00'')', 'within the limit (2 partitions)');
CALL tap.has_partition('t', 'events', 'p20261121', 'created');
UPDATE partman.part_config SET max_partitions_per_run = 100 WHERE table_name = 'events';

-- hourly names and bounds
CREATE TABLE t.h (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.h', 'created_at', 'time', '1 hour', 2);
CALL partman.create_partition_time('t.h', '2026-11-10 16:30:00');
CALL tap.partitions_are('t', 'h', 'p20261110_120000,p20261110_130000,p20261110_140000,p20261110_150000,p20261110_160000,pmax', 'hourly names');
CALL tap.partition_bound_is('t', 'h', 'p20261110_160000', '''2026-11-10 17:00:00''', 'hourly bound');

-- DATE column, monthly
CREATE TABLE t.m (id BIGINT NOT NULL AUTO_INCREMENT, d DATE NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_parent('t.m', 'd', 'time', 'monthly', 2);
CALL partman.create_partition_time('t.m', '2027-02-10 00:00:00');
CALL tap.has_partition('t', 'm', 'p202702', 'monthly partition');
CALL tap.partition_bound_is('t', 'm', 'p202702', '''2027-03-01''', 'DATE literal');

-- a value at the end of the DATETIME range: clear error, nothing created
SET @np = (SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'events');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.events'', ''9999-12-31 00:00:00'')',
                   '^partman: partition boundary is past the supported DATETIME range', 'value near 9999-12-31 refused');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events''', @np,
                  'nothing created past the DATETIME range');

-- errors
CREATE TABLE t.o(id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2}');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.o'', ''2026-11-20 00:00:00'')',
                   '^partman: table is partitioned by id, use create_partition_id', 'id table refused');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.nope'', ''2026-11-20 00:00:00'')', '^partman: not managed: t.nope', 'unmanaged table refused');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.events'', NULL)', '^partman: the value to create partitions up to is required', 'NULL value refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE maintenance_last_run IS NOT NULL', '0', 'maintenance_last_run untouched');

CALL tap.finish();
