-- convert_cutover when the first primary key column does not increase (tenant_id, id): a row written for a low tenant
-- after the copy is below the highest tenant_id of the new table, and the tail must still carry it.
-- Plan: 5 assertions.
CALL tap.plan(5);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.mt (tenant_id INT NOT NULL, id INT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (tenant_id, id));
INSERT INTO t.mt VALUES (1, 1, '2026-11-08 10:00:00'), (100, 1, '2026-11-09 10:00:00');
CREATE TABLE t.mt_new LIKE t.mt;
ALTER TABLE t.mt_new DROP PRIMARY KEY, ADD PRIMARY KEY (tenant_id, id, created_at);
CALL partman.create_partition('t.mt_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
INSERT INTO t.mt_new SELECT * FROM t.mt;
INSERT INTO t.mt VALUES (1, 2, '2026-11-10 09:00:00');

CALL tap.lives_ok('CALL partman.convert_cutover(''t.mt'', ''t.mt_new'', ''{"pre_verify": false, "batch_size": 1}'')', 'cutover');
CALL tap.query_is('SELECT COUNT(*) FROM t.mt', '3', 'the late row of tenant 1 is in the live table');
INSERT INTO t.mt VALUES (1, 3, '2026-11-10 10:00:00');
CALL tap.lives_ok('CALL partman.convert_cutover(''t.mt'', ''t.mt_new'', ''{"rollback": true}'')', 'rollback');
CALL tap.query_is('SELECT COUNT(*) FROM t.mt', '4', 'the row of tenant 1 written after the swap is copied back');
CALL tap.query_is('SELECT table_name FROM partman.part_config', 'mt_new', 'part_config names mt_new');
CALL tap.finish();
