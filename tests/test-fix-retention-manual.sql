-- manual drops: the bad-row guard of maintenance, sql_require_primary_key, the first error is reported,
-- INSTANT columns raise, an AUTO_INCREMENT index survives retention_keep_index = 0, malformed options
CALL tap.plan(20);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- 1. a far-future id: maintenance skips retention, so a manual drop must refuse (dry and real)
CREATE TABLE t.bad (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_parent('t.bad', 'id', 'id', '10', 2);
INSERT INTO t.bad VALUES (1), (5), (15), (25), (1000000000);
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.bad'', ''100'', 0, NULL, 1)', '^partman: retention failed: MAX\\(id\\) is over max_partitions_per_run', 'dry run refused');
CALL tap.throws_ok('CALL partman.drop_partition(''t.bad'', ''{"retention": "100", "keep_table": false}'')', '^partman: retention failed: MAX\\(id\\) is over', 'real run refused');
CALL tap.query_is('SELECT COUNT(*) FROM t.bad', '5', 'no row lost');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.maintenance'')', '1', 'lock released');

-- 2. sql_require_primary_key (MySQL only): no error after the partitions are gone
CREATE TABLE t.pk (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_parent('t.pk', 'id', 'id', '10', 2);
INSERT INTO t.pk VALUES (1), (15), (25);
CALL tap.mysql_only_set('sql_require_primary_key = 1');
CALL tap.lives_ok('CALL partman.drop_partition_id(''t.pk'', ''10'', 0, NULL, 1)', 'dry run with sql_require_primary_key');
CALL tap.lives_ok('CALL partman.drop_partition_id(''t.pk'', ''10'', 0, NULL, 0)', 'real run with sql_require_primary_key');
CALL tap.mysql_only_set('sql_require_primary_key = 0');
CALL tap.query_is('SELECT COUNT(*) FROM t.pk', '2', 'the expired row is gone');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''pk''', '1', 'table unchanged');

-- 3. two archive tables in the way: the message names the first, the session is restored
CREATE TABLE t.f (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_parent('t.f', 'id', 'id', '10', 2);
INSERT INTO t.f VALUES (1), (15), (25), (35);
CALL partman.run_maintenance_table('t.f', NULL, FALSE);
CREATE TABLE t.f_p0 (id BIGINT NOT NULL, PRIMARY KEY (id));
CREATE TABLE t.f_p10 (id BIGINT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.f_p0 VALUES (100);
INSERT INTO t.f_p10 VALUES (100);
SET @lwt = @@SESSION.lock_wait_timeout, @gc = @@SESSION.group_concat_max_len;
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.f'', ''10'', 1, NULL, 0)', '^partman: retention failed: archive table `t`.`f_p0` already exists and holds rows; partition p0 not archived; rename that', 'first error, with the next step');
CALL tap.query_is('SELECT COUNT(*) FROM t.f WHERE id < 20', '2', 'blocked partitions keep their rows');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.maintenance'')', '1', 'lock released after a failure');
CALL tap.query_is('SELECT @@SESSION.lock_wait_timeout = @lwt AND @@SESSION.group_concat_max_len = @gc', '1', 'session restored');

-- 4. INSTANT columns: a manual drop that does nothing raises (MySQL only)
CREATE TABLE t.i (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_parent('t.i', 'id', 'id', '10', 2);
INSERT INTO t.i VALUES (1), (15), (25), (35);
CALL tap.skip_mariadb(1, 'MariaDB INSTANT columns do not block EXCHANGE');
CALL tap.lives_ok('ALTER TABLE t.i ADD COLUMN extra INT NULL, ALGORITHM=INSTANT', 'add an INSTANT column');
CALL tap.skip_mariadb(2, 'MariaDB INSTANT columns do not block EXCHANGE');
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.i'', ''20'', 1, NULL, 1)', '^partman: retention failed: INSTANT columns block EXCHANGE', 'dry run raises');
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.i'', ''20'', 1, NULL, 0)', '^partman: retention failed: INSTANT columns block EXCHANGE', 'real run raises');

-- 5. KEY (id) is the only key that leads with the AUTO_INCREMENT column
CREATE TABLE t.a (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NULL,
  PRIMARY KEY (created_at, id), KEY k_id (id), KEY k_id_v (id, v), KEY k_v (v));
CALL partman.create_parent('t.a', 'created_at', 'time', '1 day', 3);
INSERT INTO t.a (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-12 08:00:00');
CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.drop_partition(''t.a'', ''{"retention": "1 day", "keep_table": true, "keep_index": false}'')', 'keep_index false with AUTO_INCREMENT behind a secondary key');
CALL tap.query_is('SELECT GROUP_CONCAT(DISTINCT INDEX_NAME ORDER BY INDEX_NAME) = ''k_id,PRIMARY'' FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''a_p20261110''', '1', 'one index for the counter, the others dropped');
CALL tap.set_now('2026-11-10 12:00:00');

-- 6. malformed options must not turn a dry run into a real one (MariaDB; MySQL rejects the parameter)
CREATE TABLE t.j (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_parent('t.j', 'id', 'id', '10', 2);
INSERT INTO t.j VALUES (1), (15), (25);
UPDATE partman.part_config SET retention = '10', retention_keep_table = 0 WHERE table_name = 'j';
CALL tap.throws_ok('CALL partman.drop_partition(''t.j'', ''{"dry_run": true} x'')', 'options must be a JSON object|Invalid JSON', 'trailing text');
CALL tap.throws_ok('CALL partman.drop_partition(''t.j'', ''{"dry_run": true}}'')', 'options must be a JSON object|Invalid JSON', 'extra brace');
CALL tap.query_is('SELECT COUNT(*) FROM t.j', '3', 'nothing dropped');

CALL tap.finish();
