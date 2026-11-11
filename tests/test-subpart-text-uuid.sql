-- HASH subpartitions (4 per partition, DAY interval) on the text and UUID control-column layouts: text compact
-- on CHAR(19), UUID v7 on BINARY(16), UUID v1 time-swapped on BINARY(16), UUID v7 text on CHAR(36). Each layout:
-- creation, subpartition count per partition (pmax included), premake by maintenance, retention.
-- Plan: 4 layouts x 7 assertions = 28.
CALL tap.plan(28);
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
DELETE FROM partman.part_config WHERE table_schema = 'tsu';
DROP DATABASE IF EXISTS tsu;
CREATE DATABASE tsu;

-- text, text_format compact on CHAR(19)
CREATE TABLE tsu.t_text (id BIGINT NOT NULL AUTO_INCREMENT, c CHAR(19) NOT NULL, PRIMARY KEY (id, c));
CALL tap.lives_ok('CALL partman.create_partition(''tsu.t_text'', ''c'', ''1 day'', ''{"premake": 2, "sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 4, "text_format": "compact"}'')', 't_text: create_partition with subpartitions');
CALL tap.query_is('SELECT COUNT(SUBPARTITION_NAME) = 4 * COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tsu'' AND TABLE_NAME = ''t_text'' AND PARTITION_NAME IS NOT NULL',
                  '1', 't_text: every partition has 4 subpartitions');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 't_text: maintenance premakes');
CALL tap.has_partition('tsu', 't_text', 'p20261122', 't_text: premade partition exists');
CALL tap.query_is('SELECT COUNT(SUBPARTITION_NAME) = 4 * COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tsu'' AND TABLE_NAME = ''t_text'' AND PARTITION_NAME IS NOT NULL',
                  '1', 't_text: ratio holds after maintenance');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'tsu' AND table_name = 't_text';
CALL tap.lives_ok('CALL partman.run_maintenance()', 't_text: maintenance with retention');
CALL tap.hasnt_partition('tsu', 't_text', 'p20261110', 't_text: expired partition dropped');
CALL tap.set_now('2026-11-10 12:00:00');

-- UUID v7 on BINARY(16)
CREATE TABLE tsu.t_u7 (id BIGINT NOT NULL AUTO_INCREMENT, c BINARY(16) NOT NULL, PRIMARY KEY (id, c));
CALL tap.lives_ok('CALL partman.create_partition(''tsu.t_u7'', ''c'', ''1 day'', ''{"premake": 2, "sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 4, "uuid": "v7"}'')', 't_u7: create_partition with subpartitions');
CALL tap.query_is('SELECT COUNT(SUBPARTITION_NAME) = 4 * COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tsu'' AND TABLE_NAME = ''t_u7'' AND PARTITION_NAME IS NOT NULL',
                  '1', 't_u7: every partition has 4 subpartitions');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 't_u7: maintenance premakes');
CALL tap.has_partition('tsu', 't_u7', 'p20261122', 't_u7: premade partition exists');
CALL tap.query_is('SELECT COUNT(SUBPARTITION_NAME) = 4 * COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tsu'' AND TABLE_NAME = ''t_u7'' AND PARTITION_NAME IS NOT NULL',
                  '1', 't_u7: ratio holds after maintenance');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'tsu' AND table_name = 't_u7';
CALL tap.lives_ok('CALL partman.run_maintenance()', 't_u7: maintenance with retention');
CALL tap.hasnt_partition('tsu', 't_u7', 'p20261110', 't_u7: expired partition dropped');
CALL tap.set_now('2026-11-10 12:00:00');

-- UUID v1 time-swapped on BINARY(16)
CREATE TABLE tsu.t_u1 (id BIGINT NOT NULL AUTO_INCREMENT, c BINARY(16) NOT NULL, PRIMARY KEY (id, c));
CALL tap.lives_ok('CALL partman.create_partition(''tsu.t_u1'', ''c'', ''1 day'', ''{"premake": 2, "sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 4, "uuid": "v1"}'')', 't_u1: create_partition with subpartitions');
CALL tap.query_is('SELECT COUNT(SUBPARTITION_NAME) = 4 * COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tsu'' AND TABLE_NAME = ''t_u1'' AND PARTITION_NAME IS NOT NULL',
                  '1', 't_u1: every partition has 4 subpartitions');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 't_u1: maintenance premakes');
CALL tap.has_partition('tsu', 't_u1', 'p20261122', 't_u1: premade partition exists');
CALL tap.query_is('SELECT COUNT(SUBPARTITION_NAME) = 4 * COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tsu'' AND TABLE_NAME = ''t_u1'' AND PARTITION_NAME IS NOT NULL',
                  '1', 't_u1: ratio holds after maintenance');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'tsu' AND table_name = 't_u1';
CALL tap.lives_ok('CALL partman.run_maintenance()', 't_u1: maintenance with retention');
CALL tap.hasnt_partition('tsu', 't_u1', 'p20261110', 't_u1: expired partition dropped');
CALL tap.set_now('2026-11-10 12:00:00');

-- UUID v7 text on CHAR(36)
CREATE TABLE tsu.t_u7t (id BIGINT NOT NULL AUTO_INCREMENT, c CHAR(36) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci NOT NULL, PRIMARY KEY (id, c));
CALL tap.lives_ok('CALL partman.create_partition(''tsu.t_u7t'', ''c'', ''1 day'', ''{"premake": 2, "sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 4, "uuid": "v7"}'')', 't_u7t: create_partition with subpartitions');
CALL tap.query_is('SELECT COUNT(SUBPARTITION_NAME) = 4 * COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tsu'' AND TABLE_NAME = ''t_u7t'' AND PARTITION_NAME IS NOT NULL',
                  '1', 't_u7t: every partition has 4 subpartitions');
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 't_u7t: maintenance premakes');
CALL tap.has_partition('tsu', 't_u7t', 'p20261122', 't_u7t: premade partition exists');
CALL tap.query_is('SELECT COUNT(SUBPARTITION_NAME) = 4 * COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tsu'' AND TABLE_NAME = ''t_u7t'' AND PARTITION_NAME IS NOT NULL',
                  '1', 't_u7t: ratio holds after maintenance');
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 0 WHERE table_schema = 'tsu' AND table_name = 't_u7t';
CALL tap.lives_ok('CALL partman.run_maintenance()', 't_u7t: maintenance with retention');
CALL tap.hasnt_partition('tsu', 't_u7t', 'p20261110', 't_u7t: expired partition dropped');
CALL tap.set_now('2026-11-10 12:00:00');

DELETE FROM partman.part_config WHERE table_schema = 'tsu';
DROP DATABASE IF EXISTS tsu;
SET SESSION time_zone = SYSTEM;
CALL tap.finish();
