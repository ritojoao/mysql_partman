-- A partition name may hold a comma (legal when backtick-quoted, possible on an adopted table). Retention
-- never splits names on a separator: the expired partition `p20261109,p20261110` is dropped (or archived) and
-- the real partitions p20261109 and p20261110 that come after it are untouched.
CALL tap.plan(11);
CALL tap.set_now('2026-11-12 12:00:00');
SET @partman_quiet = 1;

-- retention 5 days: cut = 2026-11-07 12:00, only the first partition (bound 2026-11-07 00:00) has expired
CREATE TABLE t.cm (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS(d) (
    PARTITION `p20261109,p20261110` VALUES LESS THAN ('2026-11-07 00:00:00'),
    PARTITION p20261109 VALUES LESS THAN ('2026-11-10 00:00:00'),
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11 00:00:00'),
    PARTITION p20261112 VALUES LESS THAN ('2026-11-13 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.cm VALUES (1, '2026-11-01 00:00:00'), (2, '2026-11-09 08:00:00'), (3, '2026-11-10 08:00:00');
CALL tap.lives_ok('CALL partman.create_parent(''t.cm'', ''d'', ''time'', ''1 day'', 1)', 'adopted');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR ''|'') FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''cm''',
                  'p20261109,p20261110|p20261109|p20261110|p20261112|p20261113|pmax', 'layout with the comma name');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.cm'', ''5 day'', 0, NULL, TRUE)', 'dry run');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''retention'' AND status = ''dry_run''',
                  'ALTER TABLE `t`.`cm` DROP PARTITION `p20261109,p20261110`', 'one quoted name, not two');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.cm'', ''5 day'', 0, NULL, FALSE)', 'drop');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR ''|'') FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''cm''',
                  'p20261109|p20261110|p20261112|p20261113|pmax', 'only the comma partition is gone');
CALL tap.query_is('SELECT COUNT(*) FROM t.cm', '2', 'the rows of the real neighbours are still there');

-- archive: EXCHANGE into an archive table named after the comma partition, then DROP of that one partition
CREATE TABLE t.cm2 (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS(d) (
    PARTITION `p20261109,p20261110` VALUES LESS THAN ('2026-11-07 00:00:00'),
    PARTITION p20261109 VALUES LESS THAN ('2026-11-10 00:00:00'),
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11 00:00:00'),
    PARTITION p20261112 VALUES LESS THAN ('2026-11-13 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.cm2 VALUES (1, '2026-11-01 00:00:00'), (2, '2026-11-09 08:00:00');
CALL partman.create_parent('t.cm2', 'd', 'time', '1 day', 1);
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.cm2'', ''5 day'', 1, ''t_archive'', FALSE)', 'archive');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.`cm2_p20261109,p20261110`', '1', 'the row is in the archive table');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR ''|'') FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''cm2''',
                  'p20261109|p20261110|p20261112|p20261113|pmax', 'archive run: the real neighbours stay');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status IN (''error'', ''alert'') AND message NOT LIKE ''partition name does not match its bound%''', '0', 'nothing logged as error (the misnamed-bound alert is expected: the fixture names partitions by hand)');

CALL tap.finish();
