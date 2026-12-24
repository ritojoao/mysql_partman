-- dump_partitioned_table_definition of a KEY-subpartitioned table created under ANSI_QUOTES prints identifiers a
-- session without that mode can replay (MySQL stores "id" in SUBPARTITION_EXPRESSION; MariaDB keeps backticks).
CALL tap.plan(4);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
SET @mode_before = @@SESSION.sql_mode;

SET SESSION sql_mode = CONCAT('ANSI_QUOTES,', @mode_before);
CREATE TABLE t.k (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS (created_at) SUBPARTITION BY KEY (id) SUBPARTITIONS 2 (
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
SET SESSION sql_mode = @mode_before;

CALL tap.lives_ok('CALL partman.create_partition(''t.k'', ''created_at'', ''1 day'', ''{"premake": 1}'')', 'adopt');
CALL partman.dump_partitioned_table_definition('t.k');
SELECT statement INTO @by FROM partman.partman_result WHERE kind = 'partition_by';
CALL tap.ok(LOCATE('"', @by) = 0, 'no double-quoted identifier');
CALL tap.ok(LOCATE('SUBPARTITION BY KEY(`id`)', @by) > 0, 'the column is in backticks');
CREATE TABLE t.copy (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok(CONCAT('ALTER TABLE t.copy ', @by), 'the statement replays');

CALL tap.finish();
