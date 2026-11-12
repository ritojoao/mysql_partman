-- drop_partition(table, options): retention once with a JSON options object, for time and id tables.
-- keep_index and reference_timestamp are the two things the positional procedures cannot say.
CALL tap.plan(52);
CALL tap.set_now('2026-11-10 12:00:00');
CALL tap.set_recursion_depth(10000);
SET @partman_quiet = 1;

CREATE TABLE t.ea (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at), KEY ix_payload (payload));
CALL partman.create_parent('t.ea', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition_time('t.ea', '2026-11-20 00:00:00');
INSERT INTO t.ea (created_at, payload)
  WITH RECURSIVE s (n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM s WHERE n < 10)
  SELECT TIMESTAMP('2026-11-10 08:00:00') + INTERVAL n DAY, 'x' FROM s;

CREATE TABLE t.eb (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at), KEY ix_payload (payload));
CALL partman.create_parent('t.eb', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition_time('t.eb', '2026-11-20 00:00:00');
INSERT INTO t.eb (created_at, payload)
  WITH RECURSIVE s (n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM s WHERE n < 10)
  SELECT TIMESTAMP('2026-11-10 08:00:00') + INTERVAL n DAY, 'x' FROM s;

CREATE TABLE t.ec (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at), KEY ix_payload (payload));
CALL partman.create_parent('t.ec', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition_time('t.ec', '2026-11-20 00:00:00');
INSERT INTO t.ec (created_at, payload)
  WITH RECURSIVE s (n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM s WHERE n < 10)
  SELECT TIMESTAMP('2026-11-10 08:00:00') + INTERVAL n DAY, 'x' FROM s;

CREATE TABLE t.ed (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at), KEY ix_payload (payload));
CALL partman.create_parent('t.ed', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition_time('t.ed', '2026-11-20 00:00:00');
INSERT INTO t.ed (created_at, payload)
  WITH RECURSIVE s (n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM s WHERE n < 10)
  SELECT TIMESTAMP('2026-11-10 08:00:00') + INTERVAL n DAY, 'x' FROM s;

CREATE TABLE t.ee (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at), KEY ix_payload (payload));
CALL partman.create_parent('t.ee', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition_time('t.ee', '2026-11-20 00:00:00');
INSERT INTO t.ee (created_at, payload)
  WITH RECURSIVE s (n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM s WHERE n < 10)
  SELECT TIMESTAMP('2026-11-10 08:00:00') + INTERVAL n DAY, 'x' FROM s;

CREATE TABLE t.ef (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at), KEY ix_payload (payload));
CALL partman.create_parent('t.ef', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition_time('t.ef', '2026-11-20 00:00:00');
INSERT INTO t.ef (created_at, payload)
  WITH RECURSIVE s (n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM s WHERE n < 10)
  SELECT TIMESTAMP('2026-11-10 08:00:00') + INTERVAL n DAY, 'x' FROM s;

CREATE TABLE t.eg (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at), KEY ix_payload (payload));
CALL partman.create_parent('t.eg', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition_time('t.eg', '2026-11-20 00:00:00');
INSERT INTO t.eg (created_at, payload)
  WITH RECURSIVE s (n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM s WHERE n < 10)
  SELECT TIMESTAMP('2026-11-10 08:00:00') + INTERVAL n DAY, 'x' FROM s;

CREATE TABLE t.eh (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at), KEY ix_payload (payload));
CALL partman.create_parent('t.eh', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition_time('t.eh', '2026-11-20 00:00:00');
INSERT INTO t.eh (created_at, payload)
  WITH RECURSIVE s (n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM s WHERE n < 10)
  SELECT TIMESTAMP('2026-11-10 08:00:00') + INTERVAL n DAY, 'x' FROM s;

-- no retention configured, for the refusal
CREATE TABLE t.ej (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.ej', 'created_at', 'time', '1 day', 3);

-- ea, eb, ec, eh: retention 2 day, drop. ed and eg archive with the column keeping indexes, ee and ef without.
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 0, retention_keep_index = 1
 WHERE table_name IN ('ea', 'eb', 'ec', 'eh');
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 1, retention_keep_index = 1
 WHERE table_name IN ('ed', 'eg');
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 1, retention_keep_index = 0
 WHERE table_name IN ('ee', 'ef');
CALL tap.partition_count_is('t', 'ea', 12, 'setup: p20261110 through p20261120 and pmax');
CALL tap.set_now('2026-11-16 12:00:00');

-- 1. {} is the positional call with every argument NULL: cut 11-14 12:00, four partitions expire
CALL tap.lives_ok('CALL partman.drop_partition(''t.ea'', ''{}'')', 'empty options');
CALL tap.partitions_are('t', 'ea', 'p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,pmax', 'configured retention applied');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.eb'', NULL, NULL, NULL, 0)', 'positional call, all NULL');
CALL tap.partitions_are('t', 'eb', 'p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,pmax', 'positional procedure unchanged');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ea'')
                 = (SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''eb'')', '1', 'same partitions left by both');
CALL tap.lives_ok('CALL partman.drop_partition(''t.ea'', NULL)', 'NULL options: nothing left to do');

-- 2. retention override: cut 11-15 12:00, only p20261114 expires
CALL tap.lives_ok('CALL partman.drop_partition(''t.ea'', ''{"retention": "1 day"}'')', 'retention override');
CALL tap.partitions_are('t', 'ea', 'p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,pmax', 'only the partition older than one day went');
CALL tap.query_is('SELECT retention FROM partman.part_config WHERE table_name = ''ea''', '2 day', 'part_config unchanged');

-- 3. dry run: the statement, nothing changed
CALL tap.lives_ok('CALL partman.drop_partition(''t.ec'', ''{"dry_run": true}'')', 'dry run');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `t`.`ec` DROP PARTITION `p20261110`, `p20261111`, `p20261112`, `p20261113`', 'statement returned');
CALL tap.partition_count_is('t', 'ec', 12, 'dry run changed nothing');
CALL tap.log_count_is('t.ec', 'retention', 'dry_run', 1, 'dry run logged');

-- 4. keep_table with keep_index: the option beats the column, absent follows it
CALL partman.drop_partition('t.ed', '{"keep_table": true, "keep_index": false}');
CALL tap.has_table('t', 'ed_p20261110', 'archive table created');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ed_p20261110'' AND INDEX_NAME <> ''PRIMARY''', '0',
                  'keep_index false beats the column (1): only the primary key');
CALL partman.drop_partition('t.ee', '{"keep_table": true, "keep_index": true}');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ee_p20261110'' AND INDEX_NAME <> ''PRIMARY''', '1',
                  'keep_index true beats the column (0): the secondary index stays');
CALL partman.drop_partition('t.ef', '{"keep_table": true}');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ef_p20261110'' AND INDEX_NAME <> ''PRIMARY''', '0',
                  'keep_index absent follows the column (0)');
CALL partman.drop_partition('t.eg', '{"keep_table": true}');
CALL tap.query_is('SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''eg_p20261110'' AND INDEX_NAME <> ''PRIMARY''', '1',
                  'keep_index absent follows the column (1)');

-- 5. reference_timestamp: now is 11-16 12:00, retention 2 day
CALL partman.drop_partition('t.eh', '{"dry_run": true}');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `t`.`eh` DROP PARTITION `p20261110`, `p20261111`, `p20261112`, `p20261113`', 'against now: four partitions');
CALL partman.drop_partition('t.eh', '{"dry_run": true, "reference_timestamp": "2026-11-19 12:00:00"}');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `t`.`eh` DROP PARTITION `p20261110`, `p20261111`, `p20261112`, `p20261113`, `p20261114`, `p20261115`, `p20261116`',
                  'three days later: three more partitions');
CALL partman.drop_partition('t.eh', '{"dry_run": true, "reference_timestamp": "2026-11-19 12:00:00.500000"}');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `t`.`eh` DROP PARTITION `p20261110`, `p20261111`, `p20261112`, `p20261113`, `p20261114`, `p20261115`, `p20261116`',
                  'fractional seconds accepted and dropped');
CALL tap.lives_ok('CALL partman.drop_partition(''t.eh'', ''{"reference_timestamp": "2026-11-01 00:00:00"}'')', 'reference in the past');
CALL tap.partition_count_is('t', 'eh', 12, 'nothing dropped');
CALL tap.lives_ok('CALL partman.drop_partition(''t.eh'', ''{"reference_timestamp": "2026-11-19 12:00:00"}'')', 'reference three days ahead, real run');
CALL tap.partitions_are('t', 'eh', 'p20261117,p20261118,p20261119,p20261120,pmax', 'seven partitions dropped');
CALL partman.drop_partition('t.eh', '{"reference_timestamp": "2030-01-01 00:00:00"}');
CALL tap.partitions_are('t', 'eh', 'p20261120,pmax', 'the last partition before pmax stays');
CALL tap.query_is('SELECT COUNT(*) FROM t.eh', '1', 'with its row');

-- 6. id table: the type is read from part_config, retention by id
CREATE TABLE t.ix (id BIGINT NOT NULL, note VARCHAR(20), PRIMARY KEY (id));
CALL partman.create_parent('t.ix', 'id', 'id', '1000', 2);
INSERT INTO t.ix (id) WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 2500) SELECT n FROM s;
CALL partman.run_maintenance_table('t.ix', NULL, FALSE);
INSERT INTO t.ix (id) WITH RECURSIVE s (n) AS (SELECT 2501 UNION ALL SELECT n + 1 FROM s WHERE n < 4500) SELECT n FROM s;
CALL tap.partitions_are('t', 'ix', 'p0,p1000,p2000,p3000,p4000,pmax', 'setup: premake from MAX(id) = 2500');
-- MAX = 4500, retention 2000: cut 2500, p0 and p1000 expired
CALL tap.lives_ok('CALL partman.drop_partition(''t.ix'', ''{"retention": "2000", "keep_table": false}'')', 'id table, retention by id');
CALL tap.partitions_are('t', 'ix', 'p2000,p3000,p4000,pmax', 'p0 and p1000 dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.ix', '2501', 'rows 2000..4500 left');
CALL tap.throws_ok('CALL partman.drop_partition(''t.ix'', ''{"retention": "1000", "reference_timestamp": "2026-11-19 12:00:00"}'')',
                   '^partman: option reference_timestamp is only for time tables$', 'reference_timestamp refused on an id table');
-- retention 1000: cut 3500, only p2000 (bound 3000)
CALL partman.drop_partition('t.ix', '{"retention": "1000", "keep_table": false, "dry_run": true}');
CALL tap.query_is('SELECT statement FROM partman.partman_result', 'ALTER TABLE `t`.`ix` DROP PARTITION `p2000`', 'dry run on an id table');

-- 8. the positional procedure for id tables still works
CALL tap.lives_ok('CALL partman.drop_partition_id(''t.ix'', ''1000'', 0, NULL, 0)', 'drop_partition_id unchanged');
CALL tap.partitions_are('t', 'ix', 'p3000,p4000,pmax', 'p2000 dropped');

-- 7. refusals
CALL tap.throws_ok('CALL partman.drop_partition(''t.ea'', ''{"foo": 1}'')', '^partman: unknown option foo$', 'unknown key');
CALL tap.throws_ok('CALL partman.drop_partition(''t.ea'', ''{"keep_index": "yes"}'')', '^partman: option keep_index must be true, false, 1 or 0$', 'invalid bool');
CALL tap.throws_ok('CALL partman.drop_partition(''t.ea'', ''{"reference_timestamp": "2026-02-30 00:00:00"}'')',
                   '^partman: option reference_timestamp must be a valid datetime', 'a date that does not exist');
CALL tap.throws_ok('CALL partman.drop_partition(''t.ea'', ''{"reference_timestamp": "yesterday"}'')',
                   '^partman: option reference_timestamp must be a valid datetime', 'not a datetime');
CALL tap.throws_ok('CALL partman.drop_partition(''t.ea'', ''{"reference_timestamp": 5}'')',
                   '^partman: option reference_timestamp must be a valid datetime', 'not a string');
CALL tap.throws_ok('CALL partman.drop_partition(''t.ea'', ''{"retention": 5}'')',
                   '^partman: option retention must be a string', 'retention is not a string');
CALL tap.throws_ok('CALL partman.drop_partition(''t.ea'', ''[1]'')', '^partman: options must be a JSON object$', 'options not an object');
CALL tap.throws_ok('CALL partman.drop_partition(''t.nope'', ''{}'')', '^partman: not managed: t.nope$', 'table not managed');
CALL tap.throws_ok('CALL partman.drop_partition(''t.ej'', ''{}'')', '^partman: no retention', 'no retention configured and none given');

-- 9. the positional wrappers refuse p_keep_table and p_keep_index outside 0, 1, NULL before any change
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.ec'', ''2 day'', 2, NULL, 0)', '^partman: p_keep_table must be 0, 1 or NULL$', 'time: keep_table 2');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.ec'', ''2 day'', -1, NULL, 0)', '^partman: p_keep_table must be 0, 1 or NULL$', 'time: keep_table -1');
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.ix'', ''1000'', 2, NULL, 0)', '^partman: p_keep_table must be 0, 1 or NULL$', 'id: keep_table 2');
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.ix'', ''1000'', -1, NULL, 0)', '^partman: p_keep_table must be 0, 1 or NULL$', 'id: keep_table -1');
CALL tap.partition_count_is('t', 'ec', 12, 'nothing was dropped');
CALL tap.partitions_are('t', 'ix', 'p3000,p4000,pmax', 'id table unchanged');
CALL tap.log_count_is('t.ec', 'retention', 'dry_run', 1, 'nothing new logged (only the earlier dry run)');

CALL tap.finish();
