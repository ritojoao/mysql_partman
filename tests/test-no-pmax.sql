-- option pmax false: a layout without the MAXVALUE partition, grown by ADD PARTITION. Time (RANGE COLUMNS), id,
-- TIMESTAMP and epoch tables; adoption of layouts without pmax; retention, inspection, manual operations,
-- gap fill, dump, check_default and the refusals.
CALL tap.plan(63);
CALL tap.set_now('2026-11-10 12:00:00');
SET SESSION time_zone = '+00:00';
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

-- ---- time, created without pmax ------------------------------------------------------------------
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, payload VARCHAR(32),
  PRIMARY KEY (id, created));
CALL tap.lives_ok('CALL partman.create_partition(''t.ev'', ''created'', ''1 day'', ''{"premake": 3, "pmax": false}'')', 'create_partition with pmax false');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_method, has_pmax) FROM partman.part_config WHERE table_name = ''ev''', 'range_columns|0', 'part_config: has_pmax 0');
CALL tap.partitions_are('t', 'ev', 'p20261110,p20261111,p20261112,p20261113', 'no pmax partition');
CALL tap.partition_bound_is('t', 'ev', 'p20261113', '''2026-11-14 00:00:00''', 'last bound');
INSERT INTO t.ev (created) VALUES ('2026-11-10 08:00:00'), ('2026-11-13 23:59:59');
CALL tap.throws_ok('INSERT INTO t.ev (created) VALUES (''2026-11-14 00:00:00'')', 'no partition for value', 'a row beyond the last bound is refused by MySQL');

-- maintenance appends with ADD PARTITION
CALL tap.set_now('2026-11-12 09:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance two days later');
CALL tap.partitions_are('t', 'ev', 'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115', 'two partitions appended');
CALL tap.partition_bound_is('t', 'ev', 'p20261115', '''2026-11-16 00:00:00''', 'new bound is exact');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev'' AND action = ''premake'' AND status = ''ok'' AND statement LIKE ''ALTER TABLE `t`.`ev` ADD PARTITION (PARTITION `p20261114` VALUES LESS THAN (''''2026-11-15 00:00:00''''), PARTITION `p20261115`%''',
                  '1', 'the statement is ADD PARTITION');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev'' AND statement LIKE ''%REORGANIZE%''', '0', 'no REORGANIZE, there is no pmax to split');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev'' AND action = ''check_pmax''', '0', 'no check_pmax');

-- dry run
CALL tap.set_now('2026-11-14 09:00:00');
CALL partman.run_maintenance_table('t.ev', NULL, TRUE);
CALL tap.partition_count_is('t', 'ev', 6, 'dry run: layout unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev'' AND status = ''dry_run'' AND statement LIKE ''%ADD PARTITION (PARTITION `p20261116` VALUES LESS THAN (''''2026-11-17 00:00:00''''), PARTITION `p20261117`%''',
                  '1', 'dry run: ADD PARTITION logged');
CALL partman.run_maintenance_table('t.ev', NULL, FALSE);
CALL tap.has_partition('t', 'ev', 'p20261117', 'real run adds the partitions');

-- inspection
CALL partman.show_partitions('t.ev', 'ASC');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE is_pmax = 1', '0', 'show_partitions: no pmax row');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261117''',
                  '2026-11-17 00:00:00 / 2026-11-18 00:00:00', 'show_partitions: the last partition has an upper bound');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p20261114', 'show_partitions: current partition');
CALL tap.query_is('SELECT COUNT(*) FROM partman.`partitions` WHERE table_name = ''ev'' AND is_pmax = 1', '0', 'partitions view: no pmax row');
CALL tap.query_is('SELECT upper_bound FROM partman.`partitions` WHERE table_name = ''ev'' AND partition_name = ''p20261117''', '2026-11-18 00:00:00', 'partitions view: last upper bound');
CALL tap.query_is('SELECT CONCAT_WS(''|'', `partitions`, premade, oldest_partition, newest_partition) FROM partman.status WHERE table_name = ''ev''',
                  '8|3|p20261110|p20261117', 'status view: newest is the last partition');
CALL partman.show_partition_name('t.ev', '2026-11-16 12:00:00');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result', 'p20261116', 'show_partition_name');

-- manual create appends too
CALL partman.create_partition_time('t.ev', '2026-11-19 00:00:00');
CALL tap.partitions_are('t', 'ev', 'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,p20261118,p20261119', 'create_partition_time appended up to the day');
CALL tap.partition_bound_is('t', 'ev', 'p20261119', '''2026-11-20 00:00:00''', 'create_partition_time: last bound');
CALL tap.lives_ok('CALL partman.create_partition_time(''t.ev'', ''2026-11-15 00:00:00'')', 'create_partition_time on an existing day does nothing');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.ev'', ''2027-06-01 00:00:00'')', '^partman: ', 'too many partitions refused');

-- retention by DROP: cut = 2026-11-20 12:00 - 2 day = 11-18 12:00; the last partition is kept
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 0 WHERE table_name = 'ev';
INSERT INTO t.ev (created) VALUES ('2026-11-18 10:00:00');
CALL tap.set_now('2026-11-20 12:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''',
                  'p20261118,p20261119,p20261120,p20261121,p20261122,p20261123', 'retention dropped until 11-18, premake appended');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '1', 'rows of the dropped partitions are gone');

-- retention by exchange
UPDATE partman.part_config SET retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'ev';
CALL tap.set_now('2026-11-22 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'ev_p20261118', 'archive table for the expired partition');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.ev_p20261118', '1', 'archive table holds the row');
CALL tap.hasnt_partition('t', 'ev', 'p20261118', 'partition gone from the parent');

-- drop_partition_time keeps the last partition, even when everything has expired
CALL partman.drop_partition_time('t.ev', '1 day', 0, NULL, 0);
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''',
                  'p20261121,p20261122,p20261123,p20261124,p20261125', 'drop_partition_time: ends at the current partition');
CALL tap.set_now('2030-01-01 00:00:00');
CALL partman.drop_partition_time('t.ev', '1 day', 0, NULL, 0);
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''',
                  'p20261125', 'drop_partition_time: the last partition is never removed');
CALL tap.set_now('2026-11-22 12:00:00');

-- gap fill works without pmax
CREATE TABLE t.gf (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE COLUMNS (created) (
    PARTITION p20261120 VALUES LESS THAN ('2026-11-21'),
    PARTITION pwide VALUES LESS THAN ('2026-11-24'));
CALL partman.create_partition('t.gf', 'created', '1 day', '{"premake": 1, "pmax": false}');
CALL tap.partitions_are('t', 'gf', 'p20261120,pwide', 'adopted without pmax; premake has nothing to add (current partition is the last)');
CALL partman.partition_gap_fill('t.gf', 0);
CALL tap.partitions_are('t', 'gf', 'p20261120,p20261121,p20261122,p20261123', 'gap fill split the last partition');
CALL tap.partition_bound_is('t', 'gf', 'p20261123', '''2026-11-24 00:00:00''', 'gap fill: the last piece ends at the old bound');

-- the dump
CALL partman.dump_partitioned_table_definition('t.gf');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY RANGE COLUMNS(`created`) (PARTITION `p20261120` VALUES LESS THAN (''''2026-11-21''''), %`p20261123` VALUES LESS THAN (''''2026-11-24 00:00:00''''))'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump: no pmax in the partition clause');
CALL tap.query_is('SELECT statement LIKE ''%"pmax": false%'' FROM partman.partman_result WHERE kind = ''create_partition''', '1', 'dump: pmax false option');

-- infinite_time_partitions = 0 without pmax: premake counts from the newest row, nothing is added without rows
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.fin (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created));
CALL partman.create_partition('t.fin', 'created', '1 day', '{"premake": 2, "pmax": false, "infinite_time_partitions": false}');
CALL tap.set_now('2026-11-20 12:00:00');
CALL partman.run_maintenance_table('t.fin', NULL, FALSE);
CALL tap.partitions_are('t', 'fin', 'p20261110,p20261111,p20261112', 'flag 0 and no rows: nothing added');
INSERT INTO t.fin (created) VALUES ('2026-11-12 10:00:00');
CALL partman.run_maintenance_table('t.fin', NULL, FALSE);
CALL tap.partitions_are('t', 'fin', 'p20261110,p20261111,p20261112,p20261113,p20261114', 'flag 0: premake 2 past the newest row');

-- ---- id, created without pmax --------------------------------------------------------------------
CREATE TABLE t.idt (id BIGINT NOT NULL PRIMARY KEY, v INT);
CALL partman.create_partition('t.idt', 'id', '10', '{"premake": 2, "pmax": false}');
CALL tap.partitions_are('t', 'idt', 'p0,p10,p20', 'id: layout without pmax');
CALL tap.partition_bound_is('t', 'idt', 'p20', '30', 'id: last bound');
CALL tap.throws_ok('INSERT INTO t.idt VALUES (30, 1)', 'no partition for value', 'id: a row beyond the last bound is refused');
INSERT INTO t.idt VALUES (5, 1), (25, 1);
CALL partman.run_maintenance_table('t.idt', NULL, FALSE);
CALL tap.partitions_are('t', 'idt', 'p0,p10,p20,p30,p40', 'id: premake counts from the highest id');
UPDATE partman.part_config SET retention = '20', retention_keep_table = 0 WHERE table_name = 'idt';
INSERT INTO t.idt VALUES (45, 1);
CALL partman.run_maintenance_table('t.idt', NULL, FALSE);
CALL tap.partitions_are('t', 'idt', 'p20,p30,p40,p50,p60', 'id: retention dropped what is 20 below the highest id; premake appended');
CALL partman.create_partition_id('t.idt', 85);
CALL tap.partition_bound_is('t', 'idt', 'p80', '90', 'create_partition_id appended up to the value');
CALL partman.show_partitions('t.idt', 'ASC');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE is_pmax = 1', '0', 'id: show_partitions has no pmax row');
CALL tap.query_is('SELECT newest_partition FROM partman.status WHERE table_name = ''idt''', 'p80', 'id: status newest partition');

-- ---- TIMESTAMP and epoch without pmax --------------------------------------------------------------
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.ts (id BIGINT NOT NULL AUTO_INCREMENT, created TIMESTAMP NOT NULL, PRIMARY KEY (id, created));
CALL partman.create_partition('t.ts', 'created', '1 day', '{"premake": 1, "pmax": false}');
CALL tap.partitions_are('t', 'ts', 'p20261110,p20261111', 'TIMESTAMP: layout without pmax');
CALL tap.partition_bound_is('t', 'ts', 'p20261111', '1794441600', 'TIMESTAMP: integer bound');
CALL tap.set_now('2026-11-12 12:00:00');
CALL partman.run_maintenance_table('t.ts', NULL, FALSE);
CALL tap.partitions_are('t', 'ts', 'p20261110,p20261111,p20261112,p20261113', 'TIMESTAMP: appended');
CREATE TABLE t.ep (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CALL tap.set_now('2026-11-10 12:00:00');
CALL partman.create_partition('t.ep', 'ts', '1 day', '{"premake": 1, "pmax": false, "epoch": "milliseconds"}');
CALL tap.partition_bound_is('t', 'ep', 'p20261111', '1794441600000', 'epoch: integer bound');
CALL tap.set_now('2026-11-12 12:00:00');
CALL partman.run_maintenance_table('t.ep', NULL, FALSE);
CALL tap.partitions_are('t', 'ep', 'p20261110,p20261111,p20261112,p20261113', 'epoch: appended');

-- ---- adoption of a layout without pmax -------------------------------------------------------------
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.td (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (TO_DAYS(created)) (
    PARTITION p20261109 VALUES LESS THAN (TO_DAYS('2026-11-10')),
    PARTITION p20261110 VALUES LESS THAN (TO_DAYS('2026-11-11')));
CALL partman.create_partition('t.td', 'created', '1 day', '{"premake": 2, "pmax": false}');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_method, has_pmax) FROM partman.part_config WHERE table_name = ''td''', 'range_to_days|0', 'TO_DAYS layout adopted without pmax');
CALL tap.partitions_are('t', 'td', 'p20261109,p20261110,p20261111,p20261112', 'TO_DAYS: appended on adoption');
CALL tap.partition_bound_is('t', 'td', 'p20261112', '740298', 'TO_DAYS: last bound');

-- ---- guards -------------------------------------------------------------------------------------------
CREATE TABLE t.r1 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE COLUMNS (created) (PARTITION p1 VALUES LESS THAN ('2026-11-10'), PARTITION p2 VALUES LESS THAN ('2026-11-11'));
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''1 day'', ''{"premake": 1}'')',
                   '^partman: last partition must be pmax .*option pmax false', 'adopting a layout without pmax needs the option');
CREATE TABLE t.r2 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE COLUMNS (created) (PARTITION p1 VALUES LESS THAN ('2026-11-10'), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''created'', ''1 day'', ''{"premake": 1, "pmax": false}'')',
                   '^partman: option pmax false: the table has a MAXVALUE partition', 'pmax false on a table that has pmax');
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''created'', ''1 day'', ''{"premake": 1, "pmax": "no"}'')',
                   '^partman: option pmax', 'pmax must be a boolean');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''r1'', ''r2'')', '0', 'nothing registered after the refusals');

-- a managed table whose layout no longer matches has_pmax: logged, not touched
CREATE TABLE t.g1 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created));
CALL partman.create_partition('t.g1', 'created', '1 day', '{"premake": 1, "pmax": false}');
ALTER TABLE t.g1 ADD PARTITION (PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.run_maintenance_table('t.g1', NULL, FALSE);
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''g1'' AND action = ''maintenance'' AND status = ''error'' AND message LIKE ''%configured without pmax%''',
                  '1', 'maintenance: a MAXVALUE partition on a has_pmax = 0 table is an error');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.g1'', ''2026-12-01 00:00:00'')', '^partman: unexpected layout', 'create_partition_time refuses the same');

-- check_default only looks at tables with a pmax
CREATE TABLE t.cd (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created));
CALL partman.create_partition('t.cd', 'created', '1 day', '{"premake": 1}');
INSERT INTO t.cd (created) VALUES ('2030-01-01 00:00:00');
CALL partman.check_default(1);
CALL tap.query_is('SELECT GROUP_CONCAT(table_name) FROM partman.partman_result', 'cd', 'check_default lists the table with pmax rows and skips the others');

-- stop managing
CALL partman.config_cleanup('t.ev');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''ev''', '0', 'config_cleanup');

CALL tap.finish();
