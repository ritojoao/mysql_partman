-- show_partitions, show_partition_info, show_partition_name: time and id tables.
-- Result sets are read from the session table partman.partman_result with @partman_quiet = 1
-- (the same call prints the result set to a client when @partman_quiet is 0).
CALL tap.plan(34);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
INSERT INTO t.events (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-11 09:00:00'), ('2026-11-11 10:00:00');

CALL tap.lives_ok('CALL partman.show_partitions(''t.events'', ''ASC'')', 'show_partitions runs');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '5', 'one row per partition, pmax included');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partman_result',
                  'p20261110,p20261111,p20261112,p20261113,pmax', 'names in order');
CALL tap.query_is('SELECT GROUP_CONCAT(`position` ORDER BY `position`) FROM partman.partman_result', '1,2,3,4,5', 'positions');
CALL tap.query_is('SELECT lower_bound IS NULL FROM partman.partman_result WHERE partition_name = ''p20261110''', '1',
                  'first partition has no lower bound');
CALL tap.query_is('SELECT upper_bound FROM partman.partman_result WHERE partition_name = ''p20261110''',
                  '2026-11-11 00:00:00', 'first upper bound');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261112''',
                  '2026-11-12 00:00:00 / 2026-11-13 00:00:00', 'bounds of a middle partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', is_pmax, '' / '', upper_bound IS NULL) FROM partman.partman_result WHERE partition_name = ''pmax''',
                  '2026-11-14 00:00:00 / 1 / 1', 'pmax: lower bound, flag, no upper bound');
CALL tap.query_is('SELECT SUM(is_pmax) FROM partman.partman_result', '1', 'only pmax is flagged');
CALL tap.query_is('SELECT GROUP_CONCAT(table_rows ORDER BY `position`) FROM partman.partman_result', '1,2,0,0,0', 'row estimates');
CALL tap.query_is('SELECT MIN(data_bytes) > 0 FROM partman.partman_result', '1', 'data bytes reported');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p20261110',
                  'current partition holds NOW()');

CALL partman.show_partitions('t.events', 'DESC');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result LIMIT 1', 'pmax', 'DESC starts at pmax');
CALL partman.show_partitions('t.events', NULL);
CALL tap.query_is('SELECT partition_name FROM partman.partman_result LIMIT 1', 'p20261110', 'NULL order is ASC');
CALL tap.throws_ok('CALL partman.show_partitions(''t.events'', ''SIDEWAYS'')', '^partman: order must be',
                   'invalid order refused');
CALL tap.throws_ok('CALL partman.show_partitions(''t.nope'', NULL)', '^partman: not managed: t.nope', 'unmanaged table refused');

CALL tap.set_now('2026-11-12 12:00:00');
CALL partman.show_partitions('t.events', NULL);
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p20261112',
                  'current partition follows the clock');

CALL tap.lives_ok('CALL partman.show_partition_info(''t.events'', ''p20261111'')', 'show_partition_info runs');
CALL tap.query_is('SELECT CONCAT(`position`, '' '', partition_name, '' '', lower_bound, '' '', upper_bound, '' '', table_rows)
                     FROM partman.partman_result',
                  '2 p20261111 2026-11-11 00:00:00 2026-11-12 00:00:00 2', 'one partition described');
CALL tap.throws_ok('CALL partman.show_partition_info(''t.events'', ''p19990101'')', '^partman: partition not found',
                   'unknown partition refused');

CALL partman.show_partition_name('t.events', '2026-11-11 05:00:00');
CALL tap.query_is('SELECT CONCAT(partition_name, '' '', partition_exists) FROM partman.partman_result', 'p20261111 1',
                  'value inside an existing partition');
CALL partman.show_partition_name('t.events', '2026-11-01 05:00:00');
CALL tap.query_is('SELECT CONCAT(partition_name, '' '', partition_exists, '' '', lower_bound IS NULL) FROM partman.partman_result',
                  'p20261110 1 1', 'value before the first bound lands in the first partition');
CALL partman.show_partition_name('t.events', '2026-11-20 05:00:00');
CALL tap.query_is('SELECT CONCAT(partition_name, '' '', partition_exists, '' '', lower_bound, '' '', upper_bound) FROM partman.partman_result',
                  'p20261120 0 2026-11-20 00:00:00 2026-11-21 00:00:00', 'value in the pmax range: the partition maintenance would create');

-- id table with an offset: [NULL,1001) [1001,2001) [2001,3001) [3001,MAXVALUE)
CREATE TABLE t.o (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2, "offset_id": 1}');
INSERT INTO t.o (id) VALUES (1500), (1600), (2500);
CALL partman.show_partitions('t.o', NULL);
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(partition_name, ''='', COALESCE(lower_bound, ''-''), ''..'', COALESCE(upper_bound, ''-''))
                                       ORDER BY `position` SEPARATOR '' '') FROM partman.partman_result',
                  'p1=-..1001 p1001=1001..2001 p2001=2001..3001 pmax=3001..-', 'id bounds are integers');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p2001',
                  'id: current is the partition of the highest id');
CALL partman.show_partition_name('t.o', 1700);
CALL tap.query_is('SELECT CONCAT(partition_name, '' '', partition_exists) FROM partman.partman_result', 'p1001 1',
                  'id value inside a partition');
CALL partman.show_partition_name('t.o', 5200);
CALL tap.query_is('SELECT CONCAT(partition_name, '' '', partition_exists, '' '', lower_bound, '' '', upper_bound) FROM partman.partman_result',
                  'p5001 0 5001 6001', 'id value in the pmax range follows the offset grid');

-- refused values and layouts
CALL tap.throws_ok('CALL partman.show_partition_name(''t.events'', ''not-a-date'')', '^partman: value is not a valid date or datetime',
                   'time table: text that is not a date refused');
CALL tap.throws_ok('CALL partman.show_partition_name(''t.events'', NULL)', '^partman: value is not a valid date or datetime',
                   'time table: NULL refused');
CALL tap.throws_ok('CALL partman.show_partition_name(''t.o'', ''12x'')', '^partman: value is not an integer',
                   'id table: text with a trailing letter refused');
CALL tap.throws_ok('CALL partman.show_partition_name(''t.o'', ''1.5'')', '^partman: value is not an integer',
                   'id table: a decimal refused');
CALL tap.throws_ok('CALL partman.show_partition_name(''t.o'', NULL)', '^partman: value is not an integer',
                   'id table: NULL refused');
CALL tap.throws_ok('CALL partman.show_partition_name(''t.nope'', ''2026-11-11'')', '^partman: not managed',
                   'unmanaged table refused');

-- a managed table that was repartitioned to pmax alone
CREATE TABLE t.lay (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.lay', 'created_at', 'time', '1 day', 2);
ALTER TABLE t.lay REMOVE PARTITIONING;
ALTER TABLE t.lay PARTITION BY RANGE COLUMNS (created_at) (PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.show_partition_name(''t.lay'', ''2026-11-11 05:00:00'')', '^partman: unexpected layout',
                   'show_partition_name: a table with only pmax refused');

CALL tap.finish();
