-- statements with more than 64 KB (about 1000 partitions): creation, maintenance and the log row
CALL tap.plan(8);
CALL tap.set_now('2026-11-10 12:00:00');

-- create_partition: 1414 daily partitions in one ALTER (failed with "Data too long for column v_list" before 0.6.0)
CREATE TABLE t.big (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_partition(''t.big'', ''created_at'', ''1 day'', ''{"start_partition": "2023-01-01"}'')',
                  'a statement longer than 64 KB');
CALL tap.partition_count_is('t', 'big', 1415, '1414 daily partitions and pmax');
CALL tap.has_partition('t', 'big', 'p20261114', 'the last one');

-- maintenance: premake raised to 1500
CREATE TABLE t.m (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.m', 'created_at', '1 day', '{"premake": 1, "start_partition": "2026-11-01"}');
UPDATE partman.part_config SET premake = 1500, max_partitions_per_run = 5000 WHERE table_name = 'm';
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.m'', 0, 0)', 'maintenance with a long REORGANIZE');
CALL tap.partition_count_is('t', 'm', 1511, 'premake created 1510 partitions and pmax stays');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''m'' AND action = ''premake'' AND status = ''ok''', '1', 'logged');
CALL tap.query_is('SELECT CHAR_LENGTH(statement) BETWEEN 16000 AND 16010 AND RIGHT(statement, 4) = '' ...'' FROM partman.part_log
                    WHERE table_name = ''m'' AND action = ''premake''', '1', 'the log keeps the start of a long statement');
CALL tap.query_is('SELECT maintenance_last_run IS NOT NULL FROM partman.part_config WHERE table_name = ''m''', '1', 'no error');

CALL tap.finish();
