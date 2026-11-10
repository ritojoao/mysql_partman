-- rows in pmax: alert and repair, guard against far-future rows
CALL tap.plan(9);
CALL tap.set_now('2026-11-14 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);

INSERT INTO t.events (created_at) VALUES ('2026-11-20 10:00:00');
CALL tap.partition_rows_is('t', 'events', 'pmax', 1, 'row landed in pmax');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance');
CALL tap.log_count_is('t.events', 'check_pmax', 'alert', 1, 'alert logged');
CALL tap.partitions_are('t', 'events',
  'p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,pmax', 'partitions cover the row');
CALL tap.partition_rows_is('t', 'events', 'pmax', 0, 'pmax empty again');
CALL tap.partition_rows_is('t', 'events', 'p20261120', 1, 'row kept');

INSERT INTO t.events (created_at) VALUES ('2099-01-01 00:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance with a year-2099 row');
CALL tap.log_count_is('t.events', 'premake', 'alert', 1, 'max_partitions_per_run alert');
CALL tap.partitions_are('t', 'events',
  'p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,pmax', 'layout untouched');
DELETE FROM t.events WHERE created_at = '2099-01-01 00:00:00';

CALL tap.finish();
