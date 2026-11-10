-- time, minute intervals: 10 and 15 minute grids, retention in minutes, rejected intervals
CALL tap.plan(20);
CALL tap.set_now('2026-11-10 13:27:45');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''10 minute'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'events', 'p20261110_132000,p20261110_133000,p20261110_134000,pmax', 'floor to :20');
CALL tap.partition_bound_is('t', 'events', 'p20261110_132000', '''2026-11-10 13:30:00''', 'first bound');
CALL tap.partition_bound_is('t', 'events', 'p20261110_134000', '''2026-11-10 13:50:00''', 'last bound');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''events''', '10 minute', 'stored form');

INSERT INTO t.events (created_at) VALUES ('2026-11-10 13:20:00'), ('2026-11-10 13:29:59'), ('2026-11-10 13:30:00');
CALL tap.partition_rows_is('t', 'events', 'p20261110_132000', 2, 'both ends of the first slot');
CALL tap.partition_rows_is('t', 'events', 'p20261110_133000', 1, 'next slot starts at :30:00');

CALL tap.set_now('2026-11-10 13:29:59');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p20261110_132000,p20261110_133000,p20261110_134000,pmax', 'same slot: nothing added');

CALL tap.set_now('2026-11-10 13:30:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261110_132000,p20261110_133000,p20261110_134000,p20261110_135000,pmax', 'next slot: one added');
CALL tap.partition_bound_is('t', 'events', 'p20261110_135000', '''2026-11-10 14:00:00''', 'bound across the hour');

CALL tap.set_now('2026-11-10 14:25:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261110_132000,p20261110_133000,p20261110_134000,p20261110_135000,p20261110_140000,p20261110_141000,p20261110_142000,p20261110_143000,p20261110_144000,pmax',
  'catches up five slots');

UPDATE partman.part_config SET retention = '30 minute', retention_keep_table = 0 WHERE table_name = 'events';
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261110_135000,p20261110_140000,p20261110_141000,p20261110_142000,p20261110_143000,p20261110_144000,pmax',
  'cut 13:55: slots ending at 13:50 or before dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '0', 'rows of dropped slots are gone');

-- 15 minute grid, plural
CREATE TABLE t.q15 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2026-11-10 13:27:00');
CALL tap.lives_ok('CALL partman.create_parent(''t.q15'', ''created_at'', ''time'', ''15 minutes'', 1)', 'create_parent 15 minutes');
CALL tap.partitions_are('t', 'q15', 'p20261110_131500,p20261110_133000,pmax', 'grid :00/:15/:30/:45');
CALL tap.partition_bound_is('t', 'q15', 'p20261110_133000', '''2026-11-10 13:45:00''', '15 minute bound');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''q15''', '15 minute', 'plural stored singular');

-- rejections
CREATE TABLE t.bad (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''7 minute'', 1)',
  '^partman: .*must divide 1440', '7 minutes do not divide a day');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''0 minute'', 1)',
  '^partman: invalid time interval', 'zero');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''7 second'', 1)',
  '^partman: .*must divide 86400', '7 seconds do not divide a day');
CALL tap.finish();
