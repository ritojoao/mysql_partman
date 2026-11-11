-- TIMESTAMP columns: PARTITION BY RANGE (UNIX_TIMESTAMP(col)) with integer bounds, names in the session
-- time zone, one stored time zone per table (part_config.time_zone), fractional seconds.
-- Fixed offsets only: the docker images have no time zone tables, so named zones cannot be tested.
CALL tap.plan(54);
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

-- ---- a table in UTC ----------------------------------------------------------------------------
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.ev'', ''created_at'', ''time'', ''1 day'', 3)', 'create_parent on a TIMESTAMP column');
CALL tap.partitions_are('t', 'ev', 'p20261110,p20261111,p20261112,p20261113,pmax', 'names are the dates');
CALL tap.partition_bound_is('t', 'ev', 'p20261110', '1794355200', 'first bound is an integer (2026-11-11 00:00 UTC)');
CALL tap.partition_bound_is('t', 'ev', 'p20261113', '1794614400', 'last bound (2026-11-14 00:00 UTC)');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_type, partition_method, epoch, time_zone) FROM partman.part_config WHERE table_name = ''ev''',
                  'time|range_unix_timestamp|none|+00:00', 'method and time zone stored');
CALL tap.query_is('SELECT LOWER(MAX(PARTITION_EXPRESSION)) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''',
                  'unix_timestamp(`created_at`)', 'partitioned by UNIX_TIMESTAMP(col)');

INSERT INTO t.ev (created_at) VALUES
  ('2026-11-10 08:00:00'), ('2026-11-11 00:00:00'), ('2026-11-11 23:59:59'), ('2026-11-13 23:59:59');
CALL tap.partition_rows_is('t', 'ev', 'p20261110', 1, 'row before the first bound');
CALL tap.partition_rows_is('t', 'ev', 'p20261111', 2, 'a row on the bound goes to the next partition');
CALL tap.partition_rows_is('t', 'ev', 'p20261113', 1, 'last second of the last day');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'pmax empty');

-- maintenance advances the layout
CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance two days later');
CALL tap.partitions_are('t', 'ev', 'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,pmax', 'premake keeps 3 ahead');
CALL tap.partition_bound_is('t', 'ev', 'p20261115', '1794787200', 'new bound is exact (2026-11-16 00:00 UTC)');

-- show_partitions and the views show date-times, not integers
CALL partman.show_partitions('t.ev', 'ASC');
CALL tap.query_is('SELECT CONCAT(lower_bound IS NULL, ''/'', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261110''',
                  '1/2026-11-11 00:00:00', 'show_partitions: first partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound IS NULL) FROM partman.partman_result WHERE partition_name = ''pmax''',
                  '2026-11-16 00:00:00 / 1', 'show_partitions: pmax lower bound is a date-time');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p20261112', 'show_partitions: current partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.`partitions` WHERE table_name = ''ev'' AND partition_name = ''p20261112''',
                  '2026-11-12 00:00:00 / 2026-11-13 00:00:00', 'partitions view: date-time bounds');

-- retention by DROP: cut = now - 2 day = 2026-11-12 12:00
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 0 WHERE table_name = 'ev';
CALL tap.set_now('2026-11-14 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'ev', 'p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,pmax', 'retention dropped the expired partitions');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '1', 'rows of the dropped partitions are gone');

-- retention by exchange into the archive schema
UPDATE partman.part_config SET retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'ev';
CALL tap.set_now('2026-11-16 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'ev_p20261113', 'archive table for the expired partition');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.ev_p20261113', '1', 'archive table holds the row');
CALL tap.partitions_are('t', 'ev', 'p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,pmax', 'layout after the exchange');

-- pmax repair: a row beyond the last bound
INSERT INTO t.ev (created_at) VALUES ('2026-11-23 10:00:00');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 1, 'row landed in pmax');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.ev', 'check_pmax', 'alert', 1, 'pmax alert logged');
CALL tap.partition_rows_is('t', 'ev', 'p20261123', 1, 'pmax repaired: the row has its own partition');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'pmax empty again');

-- manual create and drop
CALL partman.create_partition_time('t.ev', '2026-11-25 00:00:00');
CALL tap.partition_bound_is('t', 'ev', 'p20261125', '1795651200', 'create_partition_time: exact bound');
CALL tap.has_partition('t', 'ev', 'p20261124', 'create_partition_time: intermediate partition');
CALL partman.drop_partition_time('t.ev', '1 day', 0, NULL, 0);
CALL tap.hasnt_partition('t', 'ev', 'p20261114', 'drop_partition_time: expired partition gone');
CALL tap.has_partition('t', 'ev', 'p20261115', 'drop_partition_time: the next one stays');

-- gap fill: two partitions merged by hand are split again
ALTER TABLE t.ev REORGANIZE PARTITION p20261116, p20261117 INTO (PARTITION pwide VALUES LESS THAN (1794960000));
CALL partman.partition_gap_fill('t.ev', 0);
CALL tap.has_partition('t', 'ev', 'p20261116', 'gap fill: first piece');
CALL tap.has_partition('t', 'ev', 'p20261117', 'gap fill: second piece');
CALL tap.hasnt_partition('t', 'ev', 'pwide', 'gap fill: the wide partition is gone');
CALL tap.partition_bound_is('t', 'ev', 'p20261117', '1794960000', 'gap fill: last piece ends at the old bound');

-- ---- fractional seconds ------------------------------------------------------------------------
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.frac (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP(3) NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.frac'', ''created_at'', ''time'', ''1 day'', 2)', 'TIMESTAMP(3) column');
CALL tap.query_is('SELECT LOWER(MAX(PARTITION_EXPRESSION)) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''frac''',
                  'floor(unix_timestamp(`created_at`))', 'TIMESTAMP(3): FLOOR makes the expression an integer');
CALL partman.dump_partitioned_table_definition('t.frac');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY RANGE (floor(unix_timestamp(`created_at`))) (PARTITION `p20261110` VALUES LESS THAN (1794355200)%''
                     FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump keeps the expression and the integer bounds');
INSERT INTO t.frac (created_at) VALUES ('2026-11-10 23:59:59.999'), ('2026-11-11 00:00:00.000'), ('2026-11-11 00:00:00.001');
CALL tap.partition_rows_is('t', 'frac', 'p20261110', 1, 'TIMESTAMP(3): .999 stays in the day');
CALL tap.partition_rows_is('t', 'frac', 'p20261111', 2, 'TIMESTAMP(3): midnight starts the next day');
CALL tap.set_now('2026-11-11 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'frac', 'p20261110,p20261111,p20261112,p20261113,pmax', 'TIMESTAMP(3): maintenance');

-- ---- a table in another zone, maintained from sessions in other zones ----------------------------
-- local midnights of -03:00 are 03:00 UTC
SET SESSION time_zone = '-03:00';
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.brt (id BIGINT NOT NULL AUTO_INCREMENT, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.brt', 'created_at', 'time', '1 day', 3);
CALL tap.query_is('SELECT time_zone FROM partman.part_config WHERE table_name = ''brt''', '-03:00', 'time zone of the session stored');
CALL tap.partitions_are('t', 'brt', 'p20261110,p20261111,p20261112,p20261113,pmax', 'names are local dates');
CALL tap.partition_bound_is('t', 'brt', 'p20261110', '1794366000', 'bound is local midnight (03:00 UTC)');
INSERT INTO t.brt (created_at) VALUES ('2026-11-10 23:59:59'), ('2026-11-11 00:00:00');
CALL tap.partition_rows_is('t', 'brt', 'p20261110', 1, 'local 23:59:59 stays in the day');
CALL tap.partition_rows_is('t', 'brt', 'p20261111', 1, 'local midnight starts the next day');

-- the same instant, seen from UTC: 2026-11-12 16:00 UTC is 2026-11-12 13:00 in the table zone
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-12 16:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'brt', 'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,pmax', 'maintenance from a UTC session: same layout');
CALL tap.partition_bound_is('t', 'brt', 'p20261115', '1794798000', 'maintenance from a UTC session: same bound');
CALL tap.query_is('SELECT @@SESSION.time_zone', '+00:00', 'session time zone restored');

-- from a session at +09:00
SET SESSION time_zone = '+09:00';
CALL tap.set_now('2026-11-14 00:00:00');
CALL partman.run_maintenance();
CALL tap.partition_bound_is('t', 'brt', 'p20261116', '1794884400', 'maintenance from a +09:00 session: same boundaries');
CALL tap.query_is('SELECT @@SESSION.time_zone', '+09:00', 'session time zone restored again');
CALL partman.show_partitions('t.brt', 'ASC');
CALL tap.query_is('SELECT upper_bound FROM partman.partman_result WHERE partition_name = ''p20261110''',
                  '2026-11-11 00:00:00', 'show_partitions shows the bounds in the zone of the table');
CALL tap.query_is('SELECT upper_bound FROM partman.`partitions` WHERE table_name = ''brt'' AND partition_name = ''p20261110''',
                  '2026-11-11 00:00:00', 'partitions view shows the bounds in the zone of the table');

-- a failure leaves the session zone alone
SET SESSION time_zone = '+00:00';
UPDATE partman.part_config SET time_zone = 'Nowhere/Nothing' WHERE table_name = 'brt';
CALL tap.throws_ok('CALL partman.create_partition_time(''t.brt'', ''2026-12-01 00:00:00'')', 'time zone', 'unknown stored zone is an error');
CALL tap.query_is('SELECT @@SESSION.time_zone', '+00:00', 'session time zone restored after an error');

SET SESSION time_zone = SYSTEM;
CALL tap.finish();
