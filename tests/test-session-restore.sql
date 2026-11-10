-- A statement that fails inside maintenance, a manual drop, gap fill or adoption must leave the caller's
-- session as it was: lock_wait_timeout, group_concat_max_len, and the advisory lock 'partman.maintenance'
-- released. A trigger on part_log raises an error when a row of the chosen action is logged
-- (@partman_boom 1: retention, premake, gap_fill; 2: also maintenance), which makes a statement fail after
-- the procedure has changed the session.
CALL tap.plan(17);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

DROP TRIGGER IF EXISTS partman.tap_boom;
DELIMITER $$
CREATE TRIGGER partman.tap_boom BEFORE INSERT ON partman.part_log FOR EACH ROW
BEGIN
  IF (@partman_boom >= 1 AND NEW.action IN ('retention', 'premake', 'gap_fill'))
     OR (@partman_boom = 2 AND NEW.action = 'maintenance') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'boom';
  END IF;
END$$
DELIMITER ;

SET SESSION lock_wait_timeout = 77, SESSION group_concat_max_len = 2048;

-- drop_partition_time: the DROP runs, then logging it fails
CREATE TABLE t.ret (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_parent('t.ret', 'd', 'time', '1 day', 2);
CALL tap.set_now('2026-11-20 12:00:00');
SET @partman_boom = 1;
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.ret'', ''1 day'', 0, NULL, FALSE)', 'boom', 'drop_partition_time fails');
SET @partman_boom = 0;
CALL tap.is(@@SESSION.lock_wait_timeout, '77', 'drop_partition_time: lock_wait_timeout restored');
CALL tap.is(@@SESSION.group_concat_max_len, '2048', 'drop_partition_time: group_concat_max_len restored');
CALL tap.ok(IS_USED_LOCK('partman.maintenance') IS NULL, 'drop_partition_time: advisory lock released');

-- partition_gap_fill
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.gf (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS(d) (
    PARTITION pold VALUES LESS THAN ('2026-11-01 00:00:00'),
    PARTITION pwide VALUES LESS THAN ('2026-11-04 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.gf', 'd', '1 day', '{"premake": 1}');
SET @partman_boom = 1;
CALL tap.throws_ok('CALL partman.partition_gap_fill(''t.gf'', 0)', 'boom', 'partition_gap_fill fails');
SET @partman_boom = 0;
CALL tap.ok(IS_USED_LOCK('partman.maintenance') IS NULL, 'gap fill: advisory lock released');
CALL tap.is(@@SESSION.lock_wait_timeout, '77', 'gap fill: lock_wait_timeout restored');

-- adoption: create_parent runs maintenance on the adopted table, and its premake step fails
CREATE TABLE t.ad (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS(d) (
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
SET @partman_boom = 1;
CALL tap.throws_ok('CALL partman.create_parent(''t.ad'', ''d'', ''time'', ''1 day'', 3)', 'boom', 'adopting create_parent fails');
SET @partman_boom = 0;
CALL tap.is(@@SESSION.lock_wait_timeout, '77', 'adoption: lock_wait_timeout restored');
CALL tap.is(@@SESSION.group_concat_max_len, '2048', 'adoption: group_concat_max_len restored');

-- run_maintenance: the error handler of the table fails too, so the error leaves the run
CREATE TABLE t.rm (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_parent('t.rm', 'd', 'time', '1 day', 1);
UPDATE partman.part_config SET premake = 3 WHERE table_name = 'rm';
UPDATE partman.part_config SET automatic_maintenance = 0 WHERE table_name <> 'rm';
SET @partman_boom = 2;
CALL tap.throws_ok('CALL partman.run_maintenance()', 'boom', 'run_maintenance fails');
SET @partman_boom = 0;
CALL tap.ok(IS_USED_LOCK('partman.maintenance') IS NULL, 'run_maintenance: advisory lock released');
CALL tap.is(@@SESSION.lock_wait_timeout, '77', 'run_maintenance: lock_wait_timeout restored');
CALL tap.is(@@SESSION.group_concat_max_len, '2048', 'run_maintenance: group_concat_max_len restored');
CALL tap.ok(@partman_run_id IS NULL, 'run_maintenance: run id cleared');

DROP TRIGGER partman.tap_boom;
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance works again');
CALL tap.partitions_are('t', 'rm', 'p20261110,p20261111,p20261112,p20261113,pmax', 'and creates the partitions');
SET SESSION lock_wait_timeout = DEFAULT, SESSION group_concat_max_len = DEFAULT;

CALL tap.finish();
