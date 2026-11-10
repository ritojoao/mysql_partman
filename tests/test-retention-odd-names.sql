-- Retention quotes partition names: a name with a backtick (possible on an adopted table) is dropped and archived.
CALL tap.plan(8);
CALL tap.set_now('2026-11-12 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.odd (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS(d) (
    PARTITION `p``old` VALUES LESS THAN ('2026-11-09 00:00:00'),
    PARTITION p20261109 VALUES LESS THAN ('2026-11-10 00:00:00'),
    PARTITION p20261112 VALUES LESS THAN ('2026-11-13 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_parent(''t.odd'', ''d'', ''time'', ''1 day'', 1)', 'adopted');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''odd''',
                  'p`old,p20261109,p20261112,p20261113,pmax', 'layout with the odd name');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.odd'', ''1 day'', 0, NULL, TRUE)', 'dry run');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''retention'' AND status = ''dry_run''',
                  'ALTER TABLE `t`.`odd` DROP PARTITION `p``old`, `p20261109`', 'the name is quoted in the statement');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.odd'', ''1 day'', 0, NULL, FALSE)', 'drop');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''odd''',
                  'p20261112,p20261113,pmax', 'both expired partitions dropped');

-- archive: EXCHANGE into an archive table whose name holds the odd partition name
CREATE TABLE t.odd2 (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS(d) (
    PARTITION `p``old` VALUES LESS THAN ('2026-11-09 00:00:00'),
    PARTITION p20261112 VALUES LESS THAN ('2026-11-13 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.odd2 VALUES (1, '2026-11-01 00:00:00');
CALL partman.create_parent('t.odd2', 'd', 'time', '1 day', 1);
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.odd2'', ''1 day'', 1, ''t_archive'', FALSE)', 'archive');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.`odd2_p``old`', '1', 'the row is in the archive table');

CALL tap.finish();
