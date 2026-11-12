-- _drop_partition called directly: a NULL p_dry_run is a real run and takes the lock
CALL tap.plan(5);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition_time('t.events', '2026-11-14 00:00:00');
CALL tap.set_now('2026-11-14 12:00:00');
CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'setup');

CALL tap.lives_ok('CALL partman._drop_partition(''t.events'', ''time'', ''2 day'', 0, NULL, NULL, NULL, NULL)', 'p_dry_run NULL');
CALL tap.partitions_are('t', 'events', 'p20261112,p20261113,p20261114,pmax', 'NULL p_dry_run dropped the expired partitions');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.maintenance'')', '1', 'lock free afterwards');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''retention'' AND status = ''ok''', '1', 'logged as a real run');

CALL tap.finish();
