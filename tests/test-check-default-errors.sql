-- check_default: an error that propagates leaves no prepared statement (partman_q) in the caller's session.
-- Plan: 4 assertions.
CALL tap.plan(4);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- DEALLOCATE PREPARE cannot run through tap.throws_ok (prepared statement protocol), so a helper runs it.
DROP PROCEDURE IF EXISTS t.cde_unprepared;
DELIMITER $$
CREATE PROCEDURE t.cde_unprepared()
BEGIN
  -- 1243: unknown prepared statement, so nothing was left prepared
  DECLARE EXIT HANDLER FOR 1243 SET @cde_unprepared = 1;
  SET @cde_unprepared = 0;
  DEALLOCATE PREPARE partman_q;
END$$
DELIMITER ;

CREATE TABLE t.cde (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.cde', 'id', '1000', '{"premake": 2}');

-- the table is no longer partitioned: PARTITION (pmax) fails with an error that is not 1146, 1049 or 1735
ALTER TABLE t.cde REMOVE PARTITIONING;
CALL tap.throws_ok('CALL partman.check_default(1)', 'artition', 'an error other than 1146, 1049 and 1735 is raised');
CALL t.cde_unprepared();
CALL tap.query_is('SELECT @cde_unprepared', '1', 'nothing stays prepared after a failing check_default (exact count)');
CALL tap.throws_ok('CALL partman.check_default(0)', 'artition', 'the same with the existence probe');
CALL t.cde_unprepared();
CALL tap.query_is('SELECT @cde_unprepared', '1', 'nothing stays prepared after a failing check_default (probe)');

DELETE FROM partman.part_config WHERE table_schema = 't' AND table_name = 'cde';
DROP TABLE t.cde;
DROP PROCEDURE t.cde_unprepared;
CALL tap.finish();
