-- check_unique: every PRIMARY and UNIQUE key of the managed tables, and what partitioning means for it.
-- Result set (and partman.partman_result), one row per key: table_schema, table_name, key_name,
-- key_columns, control_in_key, control_is_last, note.
CALL tap.plan(15);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CREATE TABLE t.u (id BIGINT NOT NULL, d DATE NOT NULL, code VARCHAR(10) NOT NULL,
  PRIMARY KEY (id, d), UNIQUE KEY uk_code (code, d), UNIQUE KEY uk_dc (d, code), UNIQUE KEY uk_d (d), KEY ix_code (code));
CALL partman.create_parent('t.u', 'd', 'time', 'monthly', 2);
CREATE TABLE t.plain (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS(d) (PARTITION p0 VALUES LESS THAN ('2026-01-01'), PARTITION pmax VALUES LESS THAN (MAXVALUE));

CALL tap.lives_ok('CALL partman.check_unique(NULL)', 'check_unique for every managed table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '5', 'one row per unique key, plain indexes left out');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE table_name = ''plain''', '0', 'unmanaged table not listed');
CALL tap.query_is('SELECT GROUP_CONCAT(key_name ORDER BY key_name) FROM partman.partman_result WHERE table_name = ''u''',
                  'PRIMARY,uk_code,uk_d,uk_dc', 'keys of t.u');
CALL tap.query_is('SELECT key_columns FROM partman.partman_result WHERE table_name = ''u'' AND key_name = ''PRIMARY''',
                  'id,d', 'columns in key order');
CALL tap.query_is('SELECT key_columns FROM partman.partman_result WHERE table_name = ''u'' AND key_name = ''uk_dc''',
                  'd,code', 'columns of a key that starts with the control column');
CALL tap.query_is('SELECT SUM(control_in_key) FROM partman.partman_result', '5', 'MySQL puts the control column in every unique key');
CALL tap.query_is('SELECT GROUP_CONCAT(key_name) FROM partman.partman_result WHERE control_is_last = 0', 'uk_dc',
                  'control column last in the key, except uk_dc');
CALL tap.query_is('SELECT note FROM partman.partman_result WHERE key_name = ''uk_d''',
                  'unique on the control column alone: enforced across all partitions', 'note: control column alone');
CALL tap.query_is('SELECT note FROM partman.partman_result WHERE table_name = ''events''',
                  'unique only together with created_at: a value of the other columns can repeat in another partition or under another created_at value',
                  'note: unique only together with the control column');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE key_name = ''uk_code'' AND note LIKE ''unique only together with d:%''',
                  '1', 'note names the control column');

CALL partman.check_unique('t.u');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '4', 'one table: only its keys');
CALL partman.check_unique('`t`.`u`');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE table_name = ''u''', '4', 'quoted name accepted');
CALL tap.throws_ok('CALL partman.check_unique(''t.nope'')', '^partman: not managed: t.nope', 'unmanaged table refused');

CALL partman.config_cleanup('t.events');
CALL partman.check_unique(NULL);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE table_name = ''events''', '0', 'a table that is no longer managed drops out');

CALL tap.finish();
