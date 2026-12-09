-- convert_cutover on the swap that the LOCK TABLES recipe of docs/migrate_to_partman.md cannot do on MariaDB (ERROR 1192:
-- RENAME TABLE inside LOCK TABLES). The routine uses no LOCK TABLES: one atomic RENAME and an idempotent tail, so it
-- gives the same result on MySQL and MariaDB. Pins: ev_old exists, ev_new is gone, ev is partitioned, ev holds the
-- copied rows and the tail row written to the old table after the copy.
-- Plan: 4 assertions.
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

-- the swap and the tail, no LOCK TABLES
CALL partman.convert_cutover('t.ev', 't.ev_new', NULL);

CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_old''', '1', 'the RENAME inside LOCK TABLES worked: ev_old exists');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new''', '0', 'ev_new no longer exists');
CALL tap.query_is('SELECT COUNT(*) > 0 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '1', 'ev is the partitioned table');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '4', 'ev holds the copied rows and the tail');

CALL tap.finish();
