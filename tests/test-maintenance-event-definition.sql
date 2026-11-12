-- maintenance_event_definition(p_options): the CREATE EVENT text for a maintenance event, never executed by the
-- procedure; and run_maintenance_schema(p_schema), the entry point the per-schema events call.
CALL tap.plan(73);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- default: the text of the installed event, plus the partman schema
CALL partman.maintenance_event_definition(NULL);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'one row');
CALL tap.query_is('SELECT event_sql FROM partman.partman_result',
'CREATE EVENT IF NOT EXISTS `partman`.`run_maintenance_event`
  ON SCHEDULE EVERY 1 HOUR
  ON COMPLETION PRESERVE
  COMMENT ''mysql_partman: CALL partman.run_maintenance()''
  DO CALL partman.run_maintenance();', 'default: all managed tables, hourly, no DEFINER');
CALL partman.maintenance_event_definition('{}');
CALL tap.query_is('SELECT event_sql FROM partman.partman_result',
'CREATE EVENT IF NOT EXISTS `partman`.`run_maintenance_event`
  ON SCHEDULE EVERY 1 HOUR
  ON COMPLETION PRESERVE
  COMMENT ''mysql_partman: CALL partman.run_maintenance()''
  DO CALL partman.run_maintenance();', 'empty options are the default');
CALL partman.maintenance_event_definition('{"schema": null, "name": null, "every": null, "definer": null}');
CALL tap.query_is('SELECT event_sql FROM partman.partman_result',
'CREATE EVENT IF NOT EXISTS `partman`.`run_maintenance_event`
  ON SCHEDULE EVERY 1 HOUR
  ON COMPLETION PRESERVE
  COMMENT ''mysql_partman: CALL partman.run_maintenance()''
  DO CALL partman.run_maintenance();', 'JSON null counts as not given');

-- a schema
CALL partman.maintenance_event_definition('{"schema": "app"}');
CALL tap.query_is('SELECT event_sql FROM partman.partman_result',
'CREATE EVENT IF NOT EXISTS `partman`.`run_maintenance_app`
  ON SCHEDULE EVERY 1 HOUR
  ON COMPLETION PRESERVE
  COMMENT ''mysql_partman: CALL partman.run_maintenance_schema()''
  DO CALL partman.run_maintenance_schema(''app'');', 'schema: own name and the schema entry point');

-- every option
CALL partman.maintenance_event_definition('{"schema": "app", "name": "mp_app", "every": "15 MINUTE", "definer": "maint@10.0.%", "enabled": false}');
CALL tap.query_is('SELECT event_sql FROM partman.partman_result',
'CREATE DEFINER = ''maint''@''10.0.%'' EVENT IF NOT EXISTS `partman`.`mp_app`
  ON SCHEDULE EVERY 15 MINUTE
  ON COMPLETION PRESERVE
  DISABLE
  COMMENT ''mysql_partman: CALL partman.run_maintenance_schema()''
  DO CALL partman.run_maintenance_schema(''app'');', 'every option set');
CALL partman.maintenance_event_definition('{"every": "2 DAY", "enabled": true}');
CALL tap.query_is('SELECT event_sql FROM partman.partman_result',
'CREATE EVENT IF NOT EXISTS `partman`.`run_maintenance_event`
  ON SCHEDULE EVERY 2 DAY
  ON COMPLETION PRESERVE
  COMMENT ''mysql_partman: CALL partman.run_maintenance()''
  DO CALL partman.run_maintenance();', 'every and enabled without a schema');
CALL partman.maintenance_event_definition('{"enabled": 0, "name": "off_event"}');
CALL tap.query_is('SELECT event_sql FROM partman.partman_result',
'CREATE EVENT IF NOT EXISTS `partman`.`off_event`
  ON SCHEDULE EVERY 1 HOUR
  ON COMPLETION PRESERVE
  DISABLE
  COMMENT ''mysql_partman: CALL partman.run_maintenance()''
  DO CALL partman.run_maintenance();', 'enabled 0 emits DISABLE');
CALL partman.maintenance_event_definition('{"enabled": 1, "every": "999999 DAY"}');
CALL tap.query_is('SELECT event_sql LIKE ''%EVERY 999999 DAY%'' AND event_sql NOT LIKE ''%DISABLE%'' FROM partman.partman_result', '1', 'enabled 1 and the largest interval');

-- quoting
CALL partman.maintenance_event_definition('{"schema": "o''q`b"}');
CALL tap.query_is('SELECT event_sql FROM partman.partman_result',
'CREATE EVENT IF NOT EXISTS `partman`.`run_maintenance_o''q``b`
  ON SCHEDULE EVERY 1 HOUR
  ON COMPLETION PRESERVE
  COMMENT ''mysql_partman: CALL partman.run_maintenance_schema()''
  DO CALL partman.run_maintenance_schema(''o''''q`b'');', 'schema with a quote and a backtick');
CALL partman.maintenance_event_definition('{"name": "a`b"}');
CALL tap.query_is('SELECT event_sql LIKE ''CREATE EVENT IF NOT EXISTS `partman`.`a``b`%'' FROM partman.partman_result', '1', 'event name with a backtick');
CALL partman.maintenance_event_definition('{"definer": "o''u@h''ost"}');
CALL tap.query_is('SELECT event_sql LIKE ''CREATE DEFINER = ''''o''''''''u''''@''''h''''''''ost'''' EVENT IF NOT EXISTS %'' FROM partman.partman_result', '1', 'definer with quotes in both parts');
CALL partman.maintenance_event_definition('{"definer": "a@b@c"}');
CALL tap.query_is('SELECT event_sql LIKE ''CREATE DEFINER = ''''a@b''''@''''c'''' EVENT %'' FROM partman.partman_result', '1', 'definer splits at the last @');

-- name length
CALL tap.lives_ok(CONCAT('CALL partman.maintenance_event_definition(''{"name": "', REPEAT('x', 64), '"}'')'), 'name of 64 characters');
CALL tap.lives_ok(CONCAT('CALL partman.maintenance_event_definition(''{"schema": "', REPEAT('s', 48), '"}'')'), 'default name of 64 characters');
CALL tap.lives_ok(CONCAT('CALL partman.maintenance_event_definition(''{"schema": "', REPEAT('s', 64), '", "name": "short"}'')'), 'schema of 64 characters with a name');
CALL tap.lives_ok('CALL partman.maintenance_event_definition(''{"every": "999999 DAY"}'')', 'every: 999999 DAY');
CALL tap.lives_ok('CALL partman.maintenance_event_definition(''{"every": "5 MINUTE"}'')', 'every: 5 MINUTE');
CALL tap.lives_ok('CALL partman.maintenance_event_definition(''{"every": "1 MINUTE"}'')', 'every: lower boundary 1 MINUTE');
CALL tap.lives_ok('CALL partman.maintenance_event_definition(''{"every": "1 HOUR"}'')', 'every: lower boundary 1 HOUR');
CALL tap.lives_ok('CALL partman.maintenance_event_definition(''{"every": "999999 HOUR"}'')', 'every: upper boundary 999999 HOUR');

-- the procedure never creates the event
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.EVENTS WHERE EVENT_SCHEMA = ''partman'' AND EVENT_NAME NOT IN (''run_maintenance_event'', ''partition_data_async_event'')', '0', 'no event was created');

-- validation errors
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"foo": 1}'')', '^partman: unknown option foo$', 'unknown key');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"Schema": "a"}'')', '^partman: unknown option Schema$', 'keys are case sensitive');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''[1]'')', '^partman: options must be a JSON object$', 'not an object');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"schema": ""}'')', '^partman: option schema must be a string of 1 to 64 characters$', 'schema: empty');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"schema": 5}'')', '^partman: option schema must be a string of 1 to 64 characters$', 'schema: not a string');
CALL tap.throws_ok(CONCAT('CALL partman.maintenance_event_definition(''{"schema": "', REPEAT('s', 65), '"}'')'), '^partman: option schema must be a string of 1 to 64 characters$', 'schema: 65 characters');
CALL tap.throws_ok(CONCAT('CALL partman.maintenance_event_definition(''{"name": "', REPEAT('x', 65), '"}'')'), '^partman: option name is longer than 64 characters$', 'name: 65 characters');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"name": ""}'')', '^partman: option name must be a non-empty string$', 'name: empty');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"name": 7}'')', '^partman: option name must be a non-empty string$', 'name: not a string');
CALL tap.throws_ok(CONCAT('CALL partman.maintenance_event_definition(''{"schema": "', REPEAT('s', 49), '"}'')'), '^partman: default event name is longer than 64 characters, set option name$', 'default name of 65 characters');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "1 hour"}'')', '^partman: option every must be like', 'every: lower case');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "0 HOUR"}'')', '^partman: option every must be like', 'every: zero');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "1000000 HOUR"}'')', '^partman: option every must be like', 'every: seven digits');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "01 HOUR"}'')', '^partman: option every must be like', 'every: leading zero');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "-1 HOUR"}'')', '^partman: option every must be like', 'every: negative');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "1 WEEK"}'')', '^partman: option every must be like', 'every: unit not allowed');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "1 SECOND"}'')', '^partman: option every must be like', 'every: SECOND not allowed');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "1HOUR"}'')', '^partman: option every must be like', 'every: no space');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "1  HOUR"}'')', '^partman: option every must be like', 'every: two spaces');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": " 1 HOUR"}'')', '^partman: option every must be like', 'every: leading space');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": 5}'')', '^partman: option every must be like', 'every: not a string');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "1 HOUR; DROP"}'')', '^partman: option every must be like', 'every: trailing text');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": ""}'')', '^partman: option every must be like', 'every: empty string');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "x"}'')', '^partman: option every must be like', 'every: no space');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "a HOUR"}'')', '^partman: option every must be like', 'every: number not numeric');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "1.5 HOUR"}'')', '^partman: option every must be like', 'every: number with a fraction');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "5 WEEK"}'')', '^partman: option every must be like', 'every: 5 WEEK');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"every": "1 MINUTES"}'')', '^partman: option every must be like', 'every: unit longer than 6 characters');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"definer": "nohost"}'')', '^partman: option definer must be user@host$', 'definer: no @');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"definer": "@host"}'')', '^partman: option definer must be user@host$', 'definer: empty user');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"definer": "user@"}'')', '^partman: option definer must be user@host$', 'definer: empty host');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"definer": 5}'')', '^partman: option definer must be user@host$', 'definer: not a string');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"enabled": "yes"}'')', '^partman: option enabled must be true, false, 1 or 0$', 'enabled: not a boolean');
CALL tap.throws_ok('CALL partman.maintenance_event_definition(''{"enabled": 2}'')', '^partman: option enabled must be true, false, 1 or 0$', 'enabled: 2');

-- run_maintenance_schema: two schemas, one managed table each
CREATE TABLE t.a1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t_archive.b1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.a1', 'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t_archive.b1', 'c', '1 day', '{"premake": 1}');
CALL tap.partitions_are('t', 'a1', 'p20261110,p20261111,pmax', 'a1 starts with two days');
CALL tap.partitions_are('t_archive', 'b1', 'p20261110,p20261111,pmax', 'b1 starts with two days');

CALL tap.set_now('2026-11-11 12:00:00');
CALL partman.run_maintenance_schema('t_archive');
CALL tap.partitions_are('t_archive', 'b1', 'p20261110,p20261111,p20261112,pmax', 'the schema asked for is maintained');
CALL tap.partitions_are('t', 'a1', 'p20261110,p20261111,pmax', 'the other schema is not touched');
CALL tap.query_is('SELECT GROUP_CONCAT(table_schema, ''.'', table_name) FROM partman.part_log WHERE action = ''premake'' AND status = ''ok''', 't_archive.b1', 'the log names only that table');
CALL tap.query_is('SELECT COUNT(DISTINCT run_id) FROM partman.part_log WHERE action = ''premake'' AND status = ''ok''', '1', 'one run_id');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.maintenance'')', '1', 'lock released');

CALL partman.run_maintenance_schema('t');
CALL tap.partitions_are('t', 'a1', 'p20261110,p20261111,p20261112,pmax', 'now the other schema');
CALL tap.partitions_are('t_archive', 'b1', 'p20261110,p20261111,p20261112,pmax', 'and the first one is unchanged');

-- automatic_maintenance = 0 still excludes a table of the schema
UPDATE partman.part_config SET automatic_maintenance = 0 WHERE table_schema = 't';
CALL tap.set_now('2026-11-12 12:00:00');
CALL partman.run_maintenance_schema('t');
CALL tap.partitions_are('t', 'a1', 'p20261110,p20261111,p20261112,pmax', 'automatic_maintenance 0: skipped');
UPDATE partman.part_config SET automatic_maintenance = 1 WHERE table_schema = 't';

-- no managed tables: nothing to do, no error, no log row
SET @logs = (SELECT COUNT(*) FROM partman.part_log);
CALL tap.lives_ok('CALL partman.run_maintenance_schema(''no_such_schema'')', 'unknown schema is not an error');
CALL tap.lives_ok('CALL partman.run_maintenance_schema('''')', 'empty schema name is not an error');
CALL tap.query_is('SELECT COUNT(*) = @logs FROM partman.part_log', '1', 'and writes no log row');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.maintenance'') AND @partman_run_id IS NULL', '1', 'lock free, run id cleared');
CALL tap.partitions_are('t', 'a1', 'p20261110,p20261111,p20261112,pmax', 'tables untouched by that run');
CALL tap.throws_ok('CALL partman.run_maintenance_schema(NULL)', '^partman: schema must not be NULL$', 'NULL schema is refused');

-- run_maintenance() still maintains every schema
CALL partman.run_maintenance();
CALL tap.query_is('SELECT GROUP_CONCAT(n ORDER BY n) FROM (SELECT COUNT(*) AS n FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA IN (''t'', ''t_archive'') AND TABLE_NAME IN (''a1'', ''b1'') GROUP BY TABLE_SCHEMA) x', '5,5', 'run_maintenance(): both schemas');

CALL tap.finish();
