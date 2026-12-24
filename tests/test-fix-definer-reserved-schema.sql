-- Tables of the system schemas and of partman are refused by the shared name parser, so no caller can use the
-- definer's privileges to copy, move or delete their rows.
CALL tap.plan(14);

CALL tap.throws_ok('CALL partman._split_name(''mysql.user'', @s, @t)', 'is reserved', 'parser refuses mysql.user');
CALL tap.throws_ok('CALL partman._split_name(''`MySQL`.`user`'', @s, @t)', 'is reserved', 'parser refuses `MySQL`.`user`');
CALL tap.throws_ok('CALL partman._split_name(''sys.sys_config'', @s, @t)', 'is reserved', 'parser refuses sys.sys_config');
CALL tap.throws_ok('CALL partman._split_name(''partman.part_config'', @s, @t)', 'is reserved', 'parser refuses partman.part_config');
CALL tap.throws_ok('CALL partman._split_name(''`partman`.part_log'', @s, @t)', 'is reserved', 'parser refuses `partman`.part_log');
CALL tap.throws_ok('CALL partman._split_name(''information_schema.TABLES'', @s, @t)', 'is reserved', 'parser refuses information_schema.TABLES');
CALL tap.throws_ok('CALL partman._split_name(''performance_schema.threads'', @s, @t)', 'is reserved', 'parser refuses performance_schema.threads');

-- the entry points
CREATE TABLE t.x (Host CHAR(255) NOT NULL, User CHAR(32) NOT NULL, id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.x', 'id', '100', NULL);
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.x'', ''mysql.user'', NULL)', 'is reserved', 'source of partition_data_proc');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.x'', ''mysql.user'', NULL)', 'is reserved', 'target of undo_partition_proc');
CALL tap.throws_ok('CALL partman.create_partition(''partman.part_log'', ''id'', ''100'', NULL)', 'is reserved', 'create_partition');
CALL tap.throws_ok('CALL partman.convert_verify(''mysql.user'', ''t.x'', NULL)', 'is reserved', 'source of convert_verify');
CALL tap.throws_ok('CALL partman.convert_cutover(''mysql.user'', ''mysql.user_new'', NULL)', 'is reserved', 'convert_cutover');
CALL tap.throws_ok('CALL partman.show_partitions(''mysql.user'', NULL)', 'is reserved', 'a lookup of a managed table');
CALL partman._split_name('mysqlx.partman', @s, @t);
CALL tap.`is`(CONCAT(@s, '.', @t), 'mysqlx.partman', 'only the schema part, and only the whole name, is reserved');
CALL tap.finish();
