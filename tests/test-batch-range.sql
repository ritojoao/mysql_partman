-- _batch_range refuses a batch size below 1 or NULL before it builds any statement
CALL tap.plan(6);

CREATE TABLE t.br (id INT NOT NULL PRIMARY KEY);
INSERT INTO t.br VALUES (1), (2), (3);

CALL tap.throws_ok('CALL partman._batch_range(''`t`.`br`'', ''`id`'', ''`id` DESC'', ''JSON_ARRAY(CAST(`id` AS CHAR))'', ''1'', ''ASC'', NULL, 0, NULL, @w, @u, @c)',
                   '^partman: batch size must be at least 1$', 'size 0');
CALL tap.throws_ok('CALL partman._batch_range(''`t`.`br`'', ''`id`'', ''`id` DESC'', ''JSON_ARRAY(CAST(`id` AS CHAR))'', ''1'', ''ASC'', NULL, NULL, NULL, @w, @u, @c)',
                   '^partman: batch size must be at least 1$', 'size NULL');
CALL tap.throws_ok('CALL partman._batch_range(''`t`.`br`'', ''`id`'', ''`id` DESC'', ''JSON_ARRAY(CAST(`id` AS CHAR))'', ''1'', ''ASC'', NULL, -5, NULL, @w, @u, @c)',
                   '^partman: batch size must be at least 1$', 'negative size');

CALL tap._run('CALL partman._batch_range(''`t`.`br`'', ''`id`'', ''`id` DESC'', ''JSON_ARRAY(CAST(`id` AS CHAR))'', ''1'', ''ASC'', NULL, 0, NULL, @w, @u, @c)', @e, @m);
CALL tap.is(@e, '1644', 'errno 1644 (SIGNAL 45000), not 1064');
CALL tap.is(@m, 'partman: batch size must be at least 1', 'message');

CALL partman._batch_range('`t`.`br`', '`id`', '`id` DESC', 'JSON_ARRAY(CAST(`id` AS CHAR))', '1', 'ASC', NULL, 2, NULL, @w, @u, @c);
CALL tap.is(@u, '["2"]', 'size 1 and above still works: second key');

CALL tap.finish();
