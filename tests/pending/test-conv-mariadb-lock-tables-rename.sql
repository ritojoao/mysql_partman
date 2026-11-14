-- PENDING: the swap recipe of docs/migrate_to_partman.md (LOCK TABLES ... WRITE, tail, RENAME TABLE, UNLOCK TABLES) fails on MariaDB
-- Source: docs/migrate_to_partman.md section B step 4 and docs/mysql_partman_howto.md ("Online with mysql_partman only"); the
-- guide says the recipe "was run end to end on MySQL 8.0.39" and names no MariaDB variant.
-- On MariaDB 11.4 the RENAME TABLE inside LOCK TABLES is refused: ERROR 1192 (HY000): Can't execute the given command because
-- you have active locked tables or an active transaction. MySQL 8.4 accepts it. A DBA on MariaDB expects either the recipe to work
-- or the guide to give a MariaDB sequence (for example: raise the AUTO_INCREMENT of the new table, one RENAME without LOCK
-- TABLES, then the tail; see tests/shell/test-conv-concurrent-writes.sh scenario B for what that needs).
-- The test passes on MySQL and fails on MariaDB. Run by hand against MariaDB (not part of tests/run.sh).
CALL tap.plan(4);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-08 10:00:00', 1), ('2026-11-09 10:00:00', 2), ('2026-11-09 11:00:00', 3);
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', NULL);
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-10 08:00:00', 4);

-- the recipe, as written in the guide
SELECT MAX(id) INTO @copied FROM t.ev_new;
LOCK TABLES t.ev WRITE, t.ev_new WRITE;
INSERT INTO t.ev_new SELECT * FROM t.ev WHERE id > @copied;
RENAME TABLE t.ev TO t.ev_old, t.ev_new TO t.ev;
UNLOCK TABLES;

CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_old''', '1', 'the RENAME inside LOCK TABLES worked: ev_old exists');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new''', '0', 'ev_new no longer exists');
CALL tap.query_is('SELECT COUNT(*) > 0 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '1', 'ev is the partitioned table');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '4', 'ev holds the copied rows and the tail');

CALL tap.finish();
