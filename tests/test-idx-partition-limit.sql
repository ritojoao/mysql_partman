-- The server allows at most 8192 partitions (subpartitions included) per table (error 1499, ER_TOO_MANY_PARTITIONS_ERROR).
-- Creating 8192 real partitions is too slow for a test, so this file checks the cheap guard in front of it:
-- max_partitions_per_run. A call that would add more partitions than the limit is refused with a "partman: " message and
-- creates nothing; exactly the limit is allowed. The 8192 guard of the product has its own test (test-scale-many-partitions.sql).
-- Sources: MySQL manual "Partitioning Limitations" (8192 partitions); docs/log_and_errors.md (premake alert).
CALL tap.plan(16);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CALL tap.partition_count_is('t', 'events', 5, 'setup: 4 days and pmax');
UPDATE partman.part_config SET max_partitions_per_run = 5 WHERE table_name = 'events';

-- time table: ten more days needed, five allowed
CALL tap._run('CALL partman.create_partition_time(''t.events'', ''2026-11-23 00:00:00'')', @e, @m);
CALL tap.is(@e, '1644', 'create_partition_time over the limit: user-defined error');
CALL tap.matches(@m, '^partman: [0-9]+ partitions needed, more than max_partitions_per_run \\(5\\); nothing created$', 'message starts with "partman: " and names the limit');
CALL tap.partition_count_is('t', 'events', 5, 'nothing was created');
CALL tap.log_count_is('t.events', NULL, 'error', 0, 'a refused call is an exception, not a logged run error');

-- inside the limit it works, up to and including the limit
CALL tap.lives_ok('CALL partman.create_partition_time(''t.events'', ''2026-11-15 00:00:00'')', 'a call that needs 2 or fewer partitions is allowed');
CALL tap.has_partition('t', 'events', 'p20261115', 'last partition of that call');
CALL tap.lives_ok('CALL partman.create_partition_time(''t.events'', ''2026-11-20 00:00:00'')', 'a call that needs exactly 5 partitions is allowed');
CALL tap.has_partition('t', 'events', 'p20261120', 'last partition of the 5');
CALL tap.partition_count_is('t', 'events', 12, '12 partitions now (11 days and pmax)');

-- run_maintenance, with a gap of weeks: an alert instead of an exception, nothing created
CALL tap.set_now('2027-01-10 12:00:00');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.events', 'premake', 'alert', 1, 'maintenance: alert in part_log');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''premake'' AND status = ''alert'' AND message LIKE ''%max_partitions_per_run (5)%''',
                  '1', 'the alert names the limit');
CALL tap.partition_count_is('t', 'events', 12, 'maintenance created nothing either');

-- id table
CREATE TABLE t.ids (id BIGINT NOT NULL PRIMARY KEY);
CALL partman.create_parent('t.ids', 'id', 'id', '10', 2);
UPDATE partman.part_config SET max_partitions_per_run = 3 WHERE table_name = 'ids';
CALL tap.throws_ok('CALL partman.create_partition_id(''t.ids'', 1000)', '^partman: [0-9]+ partitions needed, more than max_partitions_per_run \\(3\\); nothing created$',
                   'create_partition_id over the limit: "partman: " message');
CALL tap.lives_ok('CALL partman.create_partition_id(''t.ids'', 50)', 'create_partition_id inside the limit');
-- the server limit is not reached here: a table with a few partitions is far from 8192
CALL tap.query_is('SELECT COUNT(*) < 8192 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events''', '1', 'far below the server limit of 8192');

CALL tap.finish();
