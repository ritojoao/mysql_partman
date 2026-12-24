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

-- the table is now a view on a dropped table: the probe fails with 1356, which is not one of the skipped errors
DROP TABLE t.cde;
CREATE TABLE t.cde_base (id BIGINT NOT NULL);
CREATE VIEW t.cde AS SELECT id FROM t.cde_base;
DROP TABLE t.cde_base;
CALL tap.throws_ok('CALL partman.check_default(1)', 'invalid table', 'an error other than the skipped ones is raised');
CALL t.cde_unprepared();
CALL tap.query_is('SELECT @cde_unprepared', '1', 'nothing stays prepared after a failing check_default (exact count)');
CALL tap.throws_ok('CALL partman.check_default(0)', 'invalid table', 'the same with the existence probe');
CALL t.cde_unprepared();
CALL tap.query_is('SELECT @cde_unprepared', '1', 'nothing stays prepared after a failing check_default (probe)');

DELETE FROM partman.part_config WHERE table_schema = 't' AND table_name = 'cde';
DROP VIEW t.cde;
DROP PROCEDURE t.cde_unprepared;
CALL tap.finish();
