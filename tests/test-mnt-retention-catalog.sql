-- Retention takes its limits from the real partition bounds in the catalog, never from the partition name
-- (pg_partman #776: a renamed child was dropped or kept by its name). A partition renamed by hand keeps being
-- treated by its VALUES LESS THAN limit, in both directions.
CALL tap.plan(13);
CALL tap.set_now('2026-11-01 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.cat (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.cat', 'c', '1 day', '{"premake": 1}');
INSERT INTO t.cat (c) VALUES ('2026-11-01 05:00:00'), ('2026-11-02 05:00:00'), ('2026-11-09 05:00:00'), ('2026-11-10 05:00:00');
CALL tap.set_now('2026-11-10 12:00:00');
CALL partman.run_maintenance_table('t.cat', NULL, 0);

-- an old partition renamed to a name that looks recent, and a recent one renamed to a name that looks old
ALTER TABLE t.cat REORGANIZE PARTITION p20261102 INTO (PARTITION p20991231 VALUES LESS THAN ('2026-11-03 00:00:00'));
ALTER TABLE t.cat REORGANIZE PARTITION p20261110 INTO (PARTITION p20200101 VALUES LESS THAN ('2026-11-11 00:00:00'));
CALL tap.has_partition('t', 'cat', 'p20991231', 'setup: old data under a recent-looking name');
CALL tap.has_partition('t', 'cat', 'p20200101', 'setup: today under an old-looking name');

CALL tap.lives_ok('CALL partman.drop_partition_time(''t.cat'', ''3 days'', 0, NULL, TRUE)', 'dry run');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''retention'' AND status = ''dry_run''',
                  'ALTER TABLE `t`.`cat` DROP PARTITION `p20261101`, `p20991231`, `p20261103`, `p20261104`, `p20261105`, `p20261106`',
                  'the dry run lists the partitions below the real limit, by their catalog position');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.cat'', ''3 days'', 0, NULL, FALSE)', 'drop');
CALL tap.has_partition('t', 'cat', 'p20200101', 'the old-looking name that holds today stays');
CALL tap.has_partition('t', 'cat', 'p20261107', 'the first partition within the retention stays');
CALL tap.hasnt_partition('t', 'cat', 'p20991231', 'the recent-looking name over old data is gone');
CALL tap.query_is('SELECT COUNT(*) FROM t.cat', '2', 'only the rows of the last days remain');

-- the same through run_maintenance and the configured retention, with the renamed partition as the oldest
CREATE TABLE t.cat2 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL tap.set_now('2026-11-01 12:00:00');
CALL partman.create_partition('t.cat2', 'c', '1 day', '{"premake": 1}');
CALL tap.set_now('2026-11-10 12:00:00');
CALL partman.run_maintenance_table('t.cat2', NULL, 0);
ALTER TABLE t.cat2 REORGANIZE PARTITION p20261101 INTO (PARTITION `first one` VALUES LESS THAN ('2026-11-02 00:00:00'));
ALTER TABLE t.cat2 REORGANIZE PARTITION p20261108 INTO (PARTITION keepme VALUES LESS THAN ('2026-11-09 00:00:00'));
UPDATE partman.part_config SET retention = '2 days' WHERE table_name = 'cat2';
CALL tap.set_now('2026-11-11 12:00:00');
CALL partman.run_maintenance_table('t.cat2', NULL, 0);
CALL tap.hasnt_partition('t', 'cat2', 'first one', 'maintenance drops the renamed oldest partition');
CALL tap.hasnt_partition('t', 'cat2', 'keepme', 'keepme ends 2026-11-09 00:00, before the cutoff 2026-11-09 12:00: dropped by its limit');
CALL tap.has_partition('t', 'cat2', 'p20261109', 'p20261109 ends after the cutoff: kept');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''cat2'' AND status = ''error''', '0', 'no error logged');
CALL tap.finish();
