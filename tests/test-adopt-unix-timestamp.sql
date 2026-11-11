-- adopting a TIMESTAMP table already partitioned by RANGE (UNIX_TIMESTAMP(col)), also FLOOR(UNIX_TIMESTAMP(col))
-- for TIMESTAMP(n): the session time zone at adoption is stored and used by every later run, from any session.
-- Fixed offsets only: the docker images have no time zone tables.
CALL tap.plan(39);
SET SESSION time_zone = '-03:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

-- local midnights of -03:00 are 03:00 UTC
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created TIMESTAMP NOT NULL, payload VARCHAR(32),
  PRIMARY KEY (id, created))
  PARTITION BY RANGE (UNIX_TIMESTAMP(created)) (
    PARTITION p20261109 VALUES LESS THAN (UNIX_TIMESTAMP('2026-11-10 00:00:00')),
    PARTITION p20261110 VALUES LESS THAN (UNIX_TIMESTAMP('2026-11-11 00:00:00')),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.ev (created) VALUES ('2026-11-09 10:00:00'), ('2026-11-10 23:59:59');

CALL tap.lives_ok('CALL partman.create_partition(''t.ev'', ''created'', ''1 day'', ''{"premake": 2}'')', 'adopt a UNIX_TIMESTAMP layout');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_type, partition_method, epoch, has_pmax, control_type, time_zone) FROM partman.part_config WHERE table_name = ''ev''',
                  'time|range_unix_timestamp|none|1|timestamp|-03:00', 'part_config: method and the time zone of the session');
CALL tap.partitions_are('t', 'ev', 'p20261109,p20261110,p20261111,p20261112,pmax', 'premake 2 ahead of today (local date)');
CALL tap.partition_bound_is('t', 'ev', 'p20261110', '1794366000', 'existing bound untouched (2026-11-11 00:00 -03:00)');
CALL tap.partition_bound_is('t', 'ev', 'p20261111', '1794452400', 'new bound is local midnight');
CALL tap.partition_bound_is('t', 'ev', 'p20261112', '1794538800', 'last bound');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '2', 'rows untouched by the adoption');
INSERT INTO t.ev (created) VALUES ('2026-11-11 00:00:00'), ('2026-11-12 23:59:59');
CALL tap.partition_rows_is('t', 'ev', 'p20261110', 1, 'local 23:59:59 stays in the day');
CALL tap.partition_rows_is('t', 'ev', 'p20261111', 1, 'local midnight starts the next day');
CALL tap.partition_rows_is('t', 'ev', 'p20261112', 1, 'last second of the last day');

-- maintained from a +09:00 session: 2026-11-13 09:00 +09:00 is 2026-11-12 21:00 in the table zone
SET SESSION time_zone = '+09:00';
CALL tap.set_now('2026-11-13 09:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance from another zone');
CALL tap.partitions_are('t', 'ev', 'p20261109,p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'layout follows the zone of the table');
CALL tap.partition_bound_is('t', 'ev', 'p20261114', '1794711600', 'bound is still 03:00 UTC');
CALL tap.query_is('SELECT @@SESSION.time_zone', '+09:00', 'session time zone restored');

-- inspection: bounds in the zone of the table, from a session in another zone
CALL partman.show_partitions('t.ev', 'ASC');
CALL tap.query_is('SELECT CONCAT(lower_bound IS NULL, ''/'', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261109''',
                  '1/2026-11-10 00:00:00', 'show_partitions: first partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.`partitions` WHERE table_name = ''ev'' AND partition_name = ''p20261112''',
                  '2026-11-12 00:00:00 / 2026-11-13 00:00:00', 'partitions view');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p20261112', 'show_partitions: current partition in the table zone');

-- dry run
SET SESSION time_zone = '-03:00';
CALL tap.set_now('2026-11-14 12:00:00');
CALL partman.run_maintenance_table('t.ev', NULL, TRUE);
CALL tap.partition_count_is('t', 'ev', 7, 'dry run: layout unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev'' AND status = ''dry_run'' AND statement LIKE ''%PARTITION `p20261116` VALUES LESS THAN (1794884400)%''',
                  '1', 'dry run: statement with the integer bound logged');
CALL partman.run_maintenance_table('t.ev', NULL, FALSE);
CALL tap.has_partition('t', 'ev', 'p20261116', 'real run creates it');

-- retention by DROP: cut = 2026-11-14 12:00 - 3 day = 11-11 12:00
UPDATE partman.part_config SET retention = '3 day', retention_keep_table = 0 WHERE table_name = 'ev';
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'ev', 'p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,pmax', 'retention dropped the expired partitions');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '2', 'rows of the dropped partitions are gone');

-- retention by exchange
UPDATE partman.part_config SET retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'ev';
CALL tap.set_now('2026-11-16 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'ev_p20261111', 'archive table for the expired partition');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.ev_p20261111', '1', 'archive table holds the row');

-- pmax repair
INSERT INTO t.ev (created) VALUES ('2026-11-24 10:00:00');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 1, 'row landed in pmax');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.ev', 'check_pmax', 'alert', 1, 'pmax alert logged');
CALL tap.partition_rows_is('t', 'ev', 'p20261124', 1, 'pmax repaired');

-- manual create, gap fill, dump
CALL partman.create_partition_time('t.ev', '2026-11-27 00:00:00');
CALL tap.partition_bound_is('t', 'ev', 'p20261126', '1795748400', 'create_partition_time: exact bound');
ALTER TABLE t.ev REORGANIZE PARTITION p20261118, p20261119 INTO (PARTITION pwide VALUES LESS THAN (UNIX_TIMESTAMP('2026-11-20 00:00:00')));
CALL partman.partition_gap_fill('t.ev', 0);
CALL tap.has_partition('t', 'ev', 'p20261118', 'gap fill: first piece');
CALL tap.partition_bound_is('t', 'ev', 'p20261119', '1795143600', 'gap fill: last piece ends at the old bound');
CALL partman.dump_partitioned_table_definition('t.ev');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY RANGE (unix_timestamp(`created`)) (PARTITION `p2026%'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump: RANGE (UNIX_TIMESTAMP(col)) with integer bounds');

-- TIMESTAMP(3): the layout uses FLOOR(UNIX_TIMESTAMP(col))
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.fr (id BIGINT NOT NULL AUTO_INCREMENT, created TIMESTAMP(3) NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (FLOOR(UNIX_TIMESTAMP(created))) (
    PARTITION p20261110 VALUES LESS THAN (FLOOR(UNIX_TIMESTAMP('2026-11-11 00:00:00'))),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''t.fr'', ''created'', ''1 day'', ''{"premake": 1}'')', 'adopt a FLOOR(UNIX_TIMESTAMP()) layout');
CALL tap.partitions_are('t', 'fr', 'p20261110,p20261111,pmax', 'TIMESTAMP(3): premake');
CALL tap.partition_bound_is('t', 'fr', 'p20261111', '1794452400', 'TIMESTAMP(3): bound');

-- rejections
CREATE TABLE t.r1 (id BIGINT NOT NULL AUTO_INCREMENT, created TIMESTAMP NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (UNIX_TIMESTAMP(created)) (PARTITION p1 VALUES LESS THAN (1794366000), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''1 day'', ''{"premake": 1, "pmax": false}'')',
                   '^partman: option pmax false: the table has a MAXVALUE partition', 'pmax false on a layout with pmax');
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''1 day'', ''{"premake": 1, "start_partition": "2026-11-01"}'')',
                   '^partman: option start_partition cannot be used on a table that is already partitioned', 'start_partition refused');
CREATE TABLE t.r2 (id BIGINT NOT NULL AUTO_INCREMENT, created TIMESTAMP NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (UNIX_TIMESTAMP(created)) (PARTITION p1 VALUES LESS THAN (1794366000), PARTITION p2 VALUES LESS THAN (1794452400));
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''created'', ''1 day'', ''{"premake": 1}'')',
                   '^partman: last partition must be pmax', 'no pmax partition refused');
CREATE TABLE t.r3 (id BIGINT NOT NULL AUTO_INCREMENT, created TIMESTAMP NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (UNIX_TIMESTAMP(created) DIV 2) (PARTITION p1 VALUES LESS THAN (1794366000), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.r3'', ''created'', ''1 day'', ''{"premake": 1}'')',
                   '^partman: table must be partitioned by RANGE COLUMNS', 'another expression refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''r1'', ''r2'', ''r3'')', '0', 'nothing registered after the refusals');

SET SESSION time_zone = SYSTEM;
CALL tap.finish();
