-- run_analyze, undo_partition and create_partition_time change lock_wait_timeout around the DDL they run. When
-- logging that statement fails (the DDL itself went through) they must leave the caller's session as it was.
-- A trigger on part_log raises an error when a row of the chosen action (@partman_boom_action) is logged.
CALL tap.plan(9);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

DROP TRIGGER IF EXISTS partman.tap_boom;
DELIMITER $$
CREATE TRIGGER partman.tap_boom BEFORE INSERT ON partman.part_log FOR EACH ROW
BEGIN
  IF NEW.action = @partman_boom_action THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'boom';
  END IF;
END$$
DELIMITER ;

SET SESSION lock_wait_timeout = 77;

-- run_analyze: one table, then every table
CREATE TABLE t.an (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_parent('t.an', 'd', 'time', '1 day', 2);
SET @partman_boom_action = 'analyze';
CALL tap.throws_ok('CALL partman.run_analyze(''t.an'')', 'boom', 'run_analyze of one table fails');
CALL tap.is(@@SESSION.lock_wait_timeout, '77', 'run_analyze: lock_wait_timeout restored');
CALL tap.throws_ok('CALL partman.run_analyze(NULL)', 'boom', 'run_analyze of every table fails');
CALL tap.is(@@SESSION.lock_wait_timeout, '77', 'run_analyze (all): lock_wait_timeout restored');

-- undo_partition: REMOVE PARTITIONING runs, then logging it fails
SET @partman_boom_action = 'undo';
CALL tap.throws_ok('CALL partman.undo_partition(''t.an'', 1)', 'boom', 'undo_partition fails');
CALL tap.is(@@SESSION.lock_wait_timeout, '77', 'undo_partition: lock_wait_timeout restored');

-- create_partition_time: the ADD/REORGANIZE runs, then logging it fails
CREATE TABLE t.ct (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_parent('t.ct', 'd', 'time', '1 day', 1);
SET @partman_boom_action = 'create_partition';
CALL tap.throws_ok('CALL partman.create_partition_time(''t.ct'', ''2026-11-14 00:00:00'')', 'boom', 'create_partition_time fails');
CALL tap.is(@@SESSION.lock_wait_timeout, '77', 'create_partition_time: lock_wait_timeout restored');

DROP TRIGGER partman.tap_boom;
SET @partman_boom_action = NULL;
CALL tap.lives_ok('CALL partman.run_analyze(''t.ct'')', 'run_analyze works again');
SET SESSION lock_wait_timeout = DEFAULT;

CALL tap.finish();
