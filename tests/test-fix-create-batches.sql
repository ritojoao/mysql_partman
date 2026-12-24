-- create_partition_id adds partitions in statements of 400. When a later one fails, the earlier partitions stay and
-- the error says how many.
CALL tap.plan(5);
SET @partman_quiet = 1;

CREATE TABLE t.c (id INT NOT NULL PRIMARY KEY);
CALL partman.create_parent('t.c', 'id', 'id', '10', 1);
UPDATE partman.part_config SET max_partitions_per_run = 1000 WHERE table_name = 'c';
-- a name that the second statement would generate
ALTER TABLE t.c REORGANIZE PARTITION p0 INTO (PARTITION p4500 VALUES LESS THAN (10));
SET @n = (SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'c');

CALL tap.throws_ok('CALL partman.create_partition_id(''t.c'', 6000)', '^partman: 400 partitions kept, call again to resume: ',
                   'the error says what was kept');
CALL tap.query_is('SELECT COUNT(*) - @n FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''c''',
                  '400', 'the first statement stays');
ALTER TABLE t.c REORGANIZE PARTITION p4500 INTO (PARTITION p0 VALUES LESS THAN (10));
CALL tap.lives_ok('CALL partman.create_partition_id(''t.c'', 6000)', 'the call resumes');
CALL tap.has_partition('t', 'c', 'p6000', 'up to the value');
CALL tap.has_partition('t', 'c', 'p4500', 'no gap');

CALL tap.finish();
