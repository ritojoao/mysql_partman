-- config_cleanup: stop managing a table. The part_config row goes; the table, its partitions, its data
-- and the old part_log rows stay. Logged. An error when the table is not managed.
CALL tap.plan(19);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CREATE TABLE t.o (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2}');
INSERT INTO t.events (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-11 08:00:00');
INSERT INTO t.o (id) VALUES (5), (1500);
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config', '2', 'setup: two managed tables');
SET @events_log = (SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'events');

CALL tap.lives_ok('CALL partman.config_cleanup(''t.events'')', 'config_cleanup');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''events''', '0', 'part_config row deleted');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''o''', '1', 'other table still managed');
CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,p20261113,pmax', 'partitions untouched');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '2', 'data untouched');
CALL tap.log_count_is('t.events', 'config_cleanup', 'ok', 1, 'logged once, against the table');
CALL tap.query_is('SELECT message FROM partman.part_log WHERE action = ''config_cleanup''',
                  'removed from part_config; table and partitions untouched', 'message');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''events'' AND action <> ''config_cleanup''', @events_log,
                  'earlier log rows stay');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status', '1', 'views no longer list it');

-- maintenance leaves it alone
CALL tap.set_now('2026-11-14 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance runs');
CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,p20261113,pmax', 'no partitions made for it');

CALL tap.throws_ok('CALL partman.config_cleanup(''t.events'')', '^partman: not managed: t.events', 'second call: not managed');
CALL tap.throws_ok('CALL partman.config_cleanup(NULL)', '^partman: not managed: NULL', 'NULL table');
CALL tap.throws_ok('CALL partman.config_cleanup(''t.nope'')', '^partman: not managed: t.nope', 'unknown table');
CALL tap.log_count_is(NULL, 'config_cleanup', NULL, 1, 'failed calls log nothing');

CALL tap.lives_ok('CALL partman.config_cleanup(''`t`.`o`'')', 'quoted name accepted');

-- the partitioned table can be adopted again
CALL tap.lives_ok('CALL partman.create_partition(''t.events'', ''created_at'', ''1 day'', ''{"premake": 3}'')', 'create_partition adopts it again');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''events''', '1', 'managed again');

CALL tap.finish();
