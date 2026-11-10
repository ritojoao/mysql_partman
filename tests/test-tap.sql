-- Self-test of the TAP library: every assertion in its passing form.
CALL tap.plan(24);

CALL tap.ok(1 = 1, 'ok');
CALL tap.is('abc', 'abc', 'is');
CALL tap.is(NULL, NULL, 'is: NULL equals NULL');
CALL tap.is(7, '7', 'is: numbers compare as strings');
CALL tap.isnt('abc', 'abd', 'isnt');
CALL tap.isnt('abc', NULL, 'isnt: value vs NULL');
CALL tap.matches('p20261110', '^p2026[0-9]+$', 'matches');

CREATE TABLE t.s (id INT NOT NULL PRIMARY KEY, v INT)
  PARTITION BY RANGE COLUMNS (id) (
    PARTITION p0 VALUES LESS THAN (10),
    PARTITION p10 VALUES LESS THAN (20),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.s VALUES (1, 1), (2, 2), (11, 3);

CALL tap.query_is('SELECT COUNT(*) FROM t.s', '3', 'query_is');
CALL tap.is_empty('SELECT * FROM t.s WHERE id > 100', 'is_empty');
CALL tap.lives_ok('INSERT INTO t.s VALUES (3, 3)', 'lives_ok');
CALL tap.throws_ok('INSERT INTO t.s VALUES (3, 3)', 'Duplicate entry', 'throws_ok: duplicate key');
CALL tap.throws_ok('SELECT * FROM t.nope', 'doesn''t exist', 'throws_ok: missing table');

CALL tap.has_partition('t', 's', 'p10', 'has_partition');
CALL tap.hasnt_partition('t', 's', 'p20', 'hasnt_partition');
CALL tap.partitions_are('t', 's', 'p0,p10,pmax', 'partitions_are');
CALL tap.partition_bound_is('t', 's', 'p10', '20', 'partition_bound_is');
CALL tap.partition_bound_is('t', 's', 'pmax', 'MAXVALUE', 'partition_bound_is: MAXVALUE');
CALL tap.partition_count_is('t', 's', 3, 'partition_count_is');
CALL tap.partition_rows_is('t', 's', 'p0', 3, 'partition_rows_is');
CALL tap.has_table('t', 's', 'has_table');
CALL tap.hasnt_table('t', 'nope', 'hasnt_table');

-- log_count_is counts part_log rows written after plan().
INSERT INTO partman.part_log (table_schema, table_name, action, status) VALUES ('t', 'selftest', 'premake', 'ok');
CALL tap.log_count_is('t.selftest', 'premake', 'ok', 1, 'log_count_is');
CALL tap.log_count_is(NULL, NULL, 'ok', 1, 'log_count_is: any table, any action');

-- SET timestamp inside a procedure changes the caller's session clock.
CALL tap.set_now('2026-11-10 12:00:00');
CALL tap.is(NOW(), '2026-11-10 12:00:00', 'set_now fixes NOW()');

CALL tap.finish();
