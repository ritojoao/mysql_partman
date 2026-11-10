-- time, second intervals: 10 second and 1 second grids, names with seconds, premake, maintenance with a moved
-- clock, the max_partitions_per_run guard, retention in seconds, row routing, adoption, gap fill, helpers, refusals
CALL tap.plan(43);
CALL tap.set_now('2026-11-10 13:27:45');
SET @partman_quiet = 1;

-- 10 second grid: floor to :40, premake 2 gives three partitions
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.ev'', ''created_at'', ''time'', ''10 second'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'ev', 'p20261110_132740,p20261110_132750,p20261110_132800,pmax', 'floor to :40, names carry the seconds');
CALL tap.partition_bound_is('t', 'ev', 'p20261110_132740', '''2026-11-10 13:27:50''', 'first bound');
CALL tap.partition_bound_is('t', 'ev', 'p20261110_132800', '''2026-11-10 13:28:10''', 'last bound');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''ev''', '10 second', 'stored form');

INSERT INTO t.ev (created_at) VALUES ('2026-11-10 13:27:40'), ('2026-11-10 13:27:49'), ('2026-11-10 13:27:50'), ('2026-11-10 13:28:09');
CALL tap.partition_rows_is('t', 'ev', 'p20261110_132740', 2, 'both ends of the first slot');
CALL tap.partition_rows_is('t', 'ev', 'p20261110_132750', 1, 'next slot starts at :50');
CALL tap.partition_rows_is('t', 'ev', 'p20261110_132800', 1, 'last second of the last slot');

CALL tap.set_now('2026-11-10 13:27:49');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'ev', 'p20261110_132740,p20261110_132750,p20261110_132800,pmax', 'same slot: nothing added');

CALL tap.set_now('2026-11-10 13:27:50');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'ev', 'p20261110_132740,p20261110_132750,p20261110_132800,p20261110_132810,pmax', 'next slot: one added');
CALL tap.partition_bound_is('t', 'ev', 'p20261110_132810', '''2026-11-10 13:28:20''', 'new bound');

CALL tap.set_now('2026-11-10 13:29:15');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'ev',
  'p20261110_132740,p20261110_132750,p20261110_132800,p20261110_132810,p20261110_132820,p20261110_132830,p20261110_132840,p20261110_132850,p20261110_132900,p20261110_132910,p20261110_132920,p20261110_132930,pmax',
  'catches up eight slots across the minute');

CALL partman.show_partition_name('t.ev', '2026-11-10 13:29:32');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_name, partition_exists) FROM partman.partman_result', 'p20261110_132930|1', 'show_partition_name: existing partition');
CALL partman.show_partition_name('t.ev', '2026-11-10 13:29:47');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_name, lower_bound, upper_bound, partition_exists) FROM partman.partman_result',
                  'p20261110_132940|2026-11-10 13:29:40|2026-11-10 13:29:50|0', 'show_partition_name: next slot by the naming rule');

CALL partman.dump_partitioned_table_definition('t.ev');
CALL tap.query_is('SELECT statement LIKE ''CALL partman.create_partition(''''t.ev'''', ''''created_at'''', ''''10 second'''', %'' FROM partman.partman_result WHERE kind = ''create_partition''',
                  '1', 'dump: the second interval');

UPDATE partman.part_config SET retention = '30 second', retention_keep_table = 0 WHERE table_name = 'ev';
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'ev',
  'p20261110_132840,p20261110_132850,p20261110_132900,p20261110_132910,p20261110_132920,p20261110_132930,pmax',
  'cut 13:28:45: slots ending at 13:28:40 or before dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '0', 'rows of dropped slots are gone');

-- 1 second grid: plural accepted, one partition per second, the guard against thousands of partitions
CALL tap.set_now('2026-11-10 13:27:45');
CREATE TABLE t.sec1 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.sec1'', ''created_at'', ''time'', ''1 seconds'', 3)', 'create_parent 1 seconds');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''sec1''', '1 second', 'plural stored singular');
CALL tap.partitions_are('t', 'sec1', 'p20261110_132745,p20261110_132746,p20261110_132747,p20261110_132748,pmax', 'one partition per second');
CALL tap.partition_bound_is('t', 'sec1', 'p20261110_132748', '''2026-11-10 13:27:49''', '1 second bound');
INSERT INTO t.sec1 (created_at) VALUES ('2026-11-10 13:27:46'), ('2026-11-10 13:27:48');
CALL tap.partition_rows_is('t', 'sec1', 'p20261110_132746', 1, 'row in its second');
CALL tap.partition_rows_is('t', 'sec1', 'p20261110_132748', 1, 'row in the last second');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.sec1'', ''2026-11-10 14:27:45'')',
  '^partman: 3597 partitions needed, more than max_partitions_per_run .100.; nothing created$', 'an hour of 1 second partitions is refused');
CALL tap.set_now('2026-11-10 14:27:45');
CALL partman.run_maintenance_table('t.sec1', NULL, FALSE);
CALL tap.log_count_is('t.sec1', 'premake', 'alert', 1, 'maintenance after a one hour gap: alert, same message as for other units');
CALL tap.partition_count_is('t', 'sec1', 5, 'nothing created');
CALL tap.set_now('2026-11-10 13:27:46');
CALL partman.run_maintenance_table('t.sec1', NULL, FALSE);
CALL tap.partitions_are('t', 'sec1', 'p20261110_132745,p20261110_132746,p20261110_132747,p20261110_132748,p20261110_132749,pmax', 'one second later: one partition added');

-- adoption of a RANGE COLUMNS layout with 10 second partitions
CALL tap.set_now('2026-11-10 13:00:12');
CREATE TABLE t.ad (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE COLUMNS(created) (
    PARTITION p20261110_130000 VALUES LESS THAN ('2026-11-10 13:00:10'),
    PARTITION p20261110_130010 VALUES LESS THAN ('2026-11-10 13:00:20'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''t.ad'', ''created'', ''10 second'', ''{"premake": 2}'')', 'adopt a layout of 10 second partitions');
CALL tap.partitions_are('t', 'ad', 'p20261110_130000,p20261110_130010,p20261110_130020,p20261110_130030,pmax', 'premake continues the grid');
CALL tap.partition_bound_is('t', 'ad', 'p20261110_130030', '''2026-11-10 13:00:40''', 'adopted: new bound');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''ad''', '10 second', 'adopted: stored interval');

-- a TO_DAYS layout cannot hold second bounds
CREATE TABLE t.ad2 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (TO_DAYS(created)) (
    PARTITION p1 VALUES LESS THAN (TO_DAYS('2026-11-11')),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.ad2'', ''created'', ''10 second'', ''{"premake": 1}'')',
  '^partman: interval 10 second does not fit a TO_DAYS layout', 'second interval on TO_DAYS refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''ad2''', '0', 'nothing registered after the refusal');

-- gap fill: a partition spanning three 10 second slots is split
CALL tap.set_now('2026-11-10 13:00:35');
CREATE TABLE t.gs (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE COLUMNS(created) (
    PARTITION pold VALUES LESS THAN ('2026-11-10 13:00:00'),
    PARTITION pwide VALUES LESS THAN ('2026-11-10 13:00:30'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''t.gs'', ''created'', ''10 second'', ''{"premake": 1}'')', 'adopt a layout with a wide partition');
CALL partman.partition_gap_fill('t.gs', 0);
CALL tap.partitions_are('t', 'gs', 'pold,p20261110_130000,p20261110_130010,p20261110_130020,p20261110_130030,p20261110_130040,pmax', 'wide partition split into seconds-named pieces');
CALL tap.partition_bound_is('t', 'gs', 'p20261110_130020', '''2026-11-10 13:00:30''', 'last piece ends at the old bound');

-- helpers
CALL tap.query_is('SELECT partman._time_name(''2026-11-10 13:27:45'', ''SECOND'', NULL)', 'p20261110_132745', '_time_name: seconds in the name');
CALL tap.query_is('SELECT partman._time_floor(''2026-11-10 13:27:59'', 45, ''SECOND'')', '2026-11-10 13:27:45', '_time_floor: 45 second grid since midnight');
CALL tap.query_is('SELECT partman._time_steps(''2026-11-10 13:00:00'', ''2026-11-10 13:00:59'', 10, ''SECOND'')', '5', '_time_steps: whole 10 second slots');
CALL tap.query_is('SELECT partman._time_add(''2026-11-10 23:59:59'', 1, ''SECOND'')', '2026-11-11 00:00:00', '_time_add: across midnight');

-- rejections
CREATE TABLE t.bad (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''7 second'', 1)',
  '^partman: interval 7 second must divide 86400 seconds', '7 seconds do not divide a day');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''0 second'', 1)',
  '^partman: invalid time interval: 0 second', 'zero seconds');
CREATE TABLE t.dt (id BIGINT NOT NULL AUTO_INCREMENT, d DATE NOT NULL, PRIMARY KEY (id, d));
CALL tap.throws_ok('CALL partman.create_parent(''t.dt'', ''d'', ''time'', ''10 second'', 1)',
  '^partman: a DATE column cannot be partitioned by seconds', 'a DATE column needs a day or longer interval');
CALL tap.finish();
