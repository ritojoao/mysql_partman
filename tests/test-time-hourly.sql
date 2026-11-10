-- time, hourly: names pYYYYMMDD_HHMISS, 6 hour grid, midnight crossing, rejected intervals
CALL tap.plan(20);
CALL tap.set_now('2026-11-10 13:25:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''hourly'', 3)', 'create_parent with the hourly alias');
CALL tap.partitions_are('t', 'events',
  'p20261110_130000,p20261110_140000,p20261110_150000,p20261110_160000,pmax', 'starts at the current hour');
CALL tap.partition_bound_is('t', 'events', 'p20261110_130000', '''2026-11-10 14:00:00''', 'first bound');
CALL tap.partition_bound_is('t', 'events', 'p20261110_160000', '''2026-11-10 17:00:00''', 'last bound');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''events''', '1 hour', 'alias stored as 1 hour');

INSERT INTO t.events (created_at) VALUES ('2026-11-10 13:00:00'), ('2026-11-10 13:59:59'), ('2026-11-10 14:00:00');
CALL tap.partition_rows_is('t', 'events', 'p20261110_130000', 2, 'hh:00:00 and hh:59:59 share an hour');
CALL tap.partition_rows_is('t', 'events', 'p20261110_140000', 1, 'next hour starts at hh:00:00');
CALL tap.partition_rows_is('t', 'events', 'pmax', 0, 'pmax empty');

CALL tap.set_now('2026-11-10 14:05:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events',
  'p20261110_130000,p20261110_140000,p20261110_150000,p20261110_160000,p20261110_170000,pmax', 'next hour: one added');

CALL tap.set_now('2026-11-10 23:30:00');
CALL partman.run_maintenance();
CALL tap.partition_count_is('t', 'events', 15, 'jump to 23:30: 11 partitions until 23:00, 3 past midnight, pmax');
CALL tap.partition_bound_is('t', 'events', 'p20261110_230000', '''2026-11-11 00:00:00''', 'last hour of the day ends at midnight');
CALL tap.partition_bound_is('t', 'events', 'p20261111_020000', '''2026-11-11 03:00:00''', 'last premade hour');

-- 6 hour grid: 00, 06, 12, 18
CREATE TABLE t.six (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2026-11-10 13:25:00');
CALL tap.lives_ok('CALL partman.create_parent(''t.six'', ''created_at'', ''time'', ''6 hours'', 1)', 'create_parent 6 hours');
CALL tap.partitions_are('t', 'six', 'p20261110_120000,p20261110_180000,pmax', '6 hour grid aligned to midnight');
CALL tap.partition_bound_is('t', 'six', 'p20261110_180000', '''2026-11-11 00:00:00''', '18:00 ends at midnight');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''six''', '6 hour', 'plural stored singular');

-- rejections
CREATE TABLE t.bad (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.dated (id BIGINT NOT NULL AUTO_INCREMENT, d DATE NOT NULL, PRIMARY KEY (id, d));
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''5 hour'', 1)',
  '^partman: .*must divide 1440', '5 hours do not divide a day');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''48 hour'', 1)',
  '^partman: .*must divide 1440', 'longer than a day');
CALL tap.throws_ok('CALL partman.create_parent(''t.dated'', ''d'', ''time'', ''1 hour'', 1)',
  '^partman: .*DATE column', 'DATE column rejected');
CALL tap.partition_count_is('t', 'bad', 0, 'rejected table untouched');
CALL tap.finish();
