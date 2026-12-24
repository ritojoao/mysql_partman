-- cold tier: SELECT * leaves INVISIBLE columns out of the file. Such a table is not exported, not replaced by a restore,
-- and never dropped by the warm drop, whose manifest row becomes 'failed'.
CALL tap.plan(14);
CALL tap.set_now('2026-11-12 12:00:00');
SET @partman_quiet = 1;
TRUNCATE partman.part_export;

SET @dir = COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/');
SET @dir = IF(RIGHT(@dir, 1) = '/', @dir, CONCAT(@dir, '/'));
SET @tgt = CONCAT('file://', @dir, 'mpmfix_inv', SUBSTRING(REPLACE(UUID(), '-', ''), 1, 10));

CREATE TABLE t.inv (id BIGINT NOT NULL, created_at DATETIME NOT NULL, secret VARCHAR(20) INVISIBLE, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.inv', 'created_at', 'time', '1 day', 3);
INSERT INTO t.inv (id, created_at, secret) VALUES (1, '2026-11-12 08:00:00', 'keepme');
CREATE TABLE t.inv_pa LIKE t.inv;
ALTER TABLE t.inv_pa REMOVE PARTITIONING;
INSERT INTO t.inv_pa (id, created_at, secret) VALUES (2, '2026-11-10 08:00:00', 'keepme2');
UPDATE partman.part_config SET export_target = @tgt WHERE table_name = 'inv';
SET @id = (SELECT id FROM partman.part_config WHERE table_name = 'inv');

CALL tap.throws_ok('CALL partman.export_partition(''t.inv'', ''pa'', NULL)', '^partman: cannot export a table with INVISIBLE columns', 'export_partition refuses the archive table');
CALL tap.throws_ok('CALL partman.export_partition(''t.inv'', ''p20261112'', NULL)', '^partman: cannot export a table with INVISIBLE columns', 'and the live partition');
CALL tap.lives_ok('CALL partman.export_pending(''t.inv'')', 'export_pending goes on');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export', '0', 'no manifest row');

-- a manifest row made earlier (or by a client) says verified
INSERT INTO partman.part_export (parent_schema, parent_table, partition_name, archive_schema, archive_table, target_uri,
                                 format, rows_table, rows_exported, status, started_at, finished_at)
VALUES ('t', 'inv', 'pa', 't', 'inv_pa', 'file:///old/pa.csv', 'csv', 1, 1, 'verified', '2026-11-01', '2026-11-01');
UPDATE partman.part_config SET export_warm_retention = '1 day' WHERE table_name = 'inv';

CALL partman._export_warm_drop(@id, FALSE, @failed);
CALL tap.query_is('SELECT @failed', '1', 'the warm drop reports it');
CALL tap.query_is('SELECT secret FROM t.inv_pa', 'keepme2', 'the archive table and its values stay');
CALL tap.query_is('SELECT status FROM partman.part_export', 'failed', 'the manifest row is not verified any more');
CALL tap.log_count_is('t.inv', 'export_drop', 'alert', 1, 'an alert is logged');
ALTER TABLE t.inv_pa MODIFY secret VARCHAR(20);
CALL partman._export_warm_drop(@id, FALSE, @failed);
CALL tap.query_is('SELECT COUNT(*) FROM t.inv_pa', '1', 'made VISIBLE: the old export still does not allow the drop');

ALTER TABLE t.inv_pa MODIFY secret VARCHAR(20) INVISIBLE;
UPDATE partman.part_export SET status = 'verified';
CALL tap.throws_ok('CALL partman.restore_partition(''t.inv'', ''pa'', ''{"replace": true}'')', '^partman: cannot replace a table with INVISIBLE columns', 'restore does not replace it');
CALL tap.query_is('SELECT secret FROM t.inv_pa', 'keepme2', 'the values stay');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME LIKE ''inv\\_pa%''', '1', 'no side table');


-- the refused table does not stop the next one
UPDATE partman.part_export SET status = 'failed';
CREATE TABLE t.inv_pb LIKE t.inv_pa;
ALTER TABLE t.inv_pb MODIFY secret VARCHAR(20);
INSERT INTO t.inv_pb (id, created_at, secret) VALUES (3, '2026-11-09 08:00:00', 'x');
CALL partman.export_pending('t.inv');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE partition_name = ''pb''', 'verified', 'the next archive table is exported');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export'' AND status = ''error'' AND message LIKE ''pa not exported: %INVISIBLE%'' AND id = (SELECT MAX(id) FROM partman.part_log WHERE message LIKE ''pa %'')', '1', 'and the refusal is logged');

CALL tap.finish();
