-- drop_partition_time and drop_partition_id refuse a p_dry_run other than 0, 1 or NULL
-- (BOOL is TINYINT, so 2 would otherwise run as a dry run and hide a real drop).
CALL tap.plan(12);
CALL tap.set_now('2026-11-16 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.da (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.da', 'created_at', 'time', '1 day', 3);

CREATE TABLE t.db (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.db', 'id', '1000', '{"premake": 2, "offset_id": 1}');

CALL tap.throws_ok('CALL partman.drop_partition_time(''t.da'', ''2 day'', 0, NULL, 2)', '^partman: dry_run must be 0, 1 or NULL$', 'time: p_dry_run 2 refused');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.da'', ''2 day'', 0, NULL, 5)', '^partman: dry_run must be 0, 1 or NULL$', 'time: p_dry_run 5 refused');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.da'', ''2 day'', 0, NULL, -1)', '^partman: dry_run must be 0, 1 or NULL$', 'time: p_dry_run -1 refused');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.da'', ''2 day'', 0, NULL, 0)', 'time: p_dry_run 0');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.da'', ''2 day'', 0, NULL, 1)', 'time: p_dry_run 1');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.da'', ''2 day'', 0, NULL, NULL)', 'time: p_dry_run NULL');

CALL tap.throws_ok('CALL partman.drop_partition_id(''t.db'', ''2000'', 0, NULL, 2)', '^partman: dry_run must be 0, 1 or NULL$', 'id: p_dry_run 2 refused');
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.db'', ''2000'', 0, NULL, 5)', '^partman: dry_run must be 0, 1 or NULL$', 'id: p_dry_run 5 refused');
CALL tap.throws_ok('CALL partman.drop_partition_id(''t.db'', ''2000'', 0, NULL, -1)', '^partman: dry_run must be 0, 1 or NULL$', 'id: p_dry_run -1 refused');
CALL tap.lives_ok('CALL partman.drop_partition_id(''t.db'', ''2000'', 0, NULL, 0)', 'id: p_dry_run 0');
CALL tap.lives_ok('CALL partman.drop_partition_id(''t.db'', ''2000'', 0, NULL, 1)', 'id: p_dry_run 1');
CALL tap.lives_ok('CALL partman.drop_partition_id(''t.db'', ''2000'', 0, NULL, NULL)', 'id: p_dry_run NULL');

CALL tap.finish();
