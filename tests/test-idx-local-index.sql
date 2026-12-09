-- Indexes are local to a partition: ALTER TABLE ADD INDEX on the parent is applied to every partition, and a
-- partition that run_maintenance creates later has the index too (there is no global index).
-- Sources: MySQL manual "Partitioning Limitations"; the index is part of the table definition, REORGANIZE/ADD PARTITION copy it.
CALL tap.plan(13);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, user_id INT NOT NULL, payload VARCHAR(32),
  PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
INSERT INTO t.events (created_at, user_id) VALUES ('2026-11-10 08:00:00', 1), ('2026-11-11 08:00:00', 2), ('2026-11-12 08:00:00', 1);

CALL tap.lives_ok('ALTER TABLE t.events ADD INDEX ix_user (user_id), ADD INDEX ix_user_created (user_id, created_at)', 'ADD INDEX on the partitioned parent');
CALL tap.query_is('SELECT GROUP_CONCAT(DISTINCT INDEX_NAME ORDER BY INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events''', 'ix_user,ix_user_created,PRIMARY', 'information_schema.STATISTICS lists the indexes once per table (one definition)');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events''', '5',
                  'five partitions, all covered by that one definition');
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events'' AND INDEX_NAME = ''ix_user'') = 1',
                  '1', 'a single-column index has one STATISTICS row, not one per partition');

CALL tap.query_is('SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events'' AND INDEX_NAME = ''ix_user_created''', '2',
                  'two-column index: two STATISTICS rows');

-- every partition can serve the index: each one is searchable through it without error
CALL tap.query_is('SELECT SUM(c) FROM (SELECT (SELECT COUNT(*) FROM t.events PARTITION (p20261110) FORCE INDEX (ix_user) WHERE user_id = 1) AS c) AS x', '1',
                  'p20261110 uses ix_user');
CALL tap.query_is('SELECT SUM(c) FROM (SELECT (SELECT COUNT(*) FROM t.events PARTITION (p20261113) FORCE INDEX (ix_user) WHERE user_id = 1) AS c) AS x', '0',
                  'an empty partition has it as well (FORCE INDEX works)');

-- a partition created by run_maintenance inherits it
CALL tap.set_now('2026-11-13 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'events', 'p20261116', 'maintenance created p20261116');
CALL tap.query_is('SELECT COUNT(*) FROM t.events PARTITION (p20261116) FORCE INDEX (ix_user_created) WHERE user_id = 1', '0',
                  'the new partition has the indexes added before it existed');
INSERT INTO t.events (created_at, user_id) VALUES ('2026-11-16 08:00:00', 7);
CALL tap.query_is('SELECT COUNT(*) FROM t.events PARTITION (p20261116) FORCE INDEX (ix_user) WHERE user_id = 7', '1',
                  'a row inserted into the new partition is found through the index');
CALL tap.query_is('SELECT GROUP_CONCAT(DISTINCT INDEX_NAME ORDER BY INDEX_NAME) FROM information_schema.STATISTICS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events''', 'ix_user,ix_user_created,PRIMARY', 'definition unchanged after maintenance');

-- an index added after the new partitions exist reaches them too
CALL tap.lives_ok('ALTER TABLE t.events ADD INDEX ix_payload (payload)', 'ADD INDEX after maintenance');
CALL tap.query_is('SELECT COUNT(*) FROM t.events PARTITION (p20261116) FORCE INDEX (ix_payload) WHERE payload IS NULL', '1',
                  'ix_payload is usable in the newest partition');

CALL tap.finish();
