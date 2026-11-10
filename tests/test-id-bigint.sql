-- id, values above 2^32, BIGINT and BIGINT UNSIGNED columns
CALL tap.plan(17);

CREATE TABLE t.big (id BIGINT NOT NULL, PRIMARY KEY (id));
CREATE TABLE t.u (id BIGINT UNSIGNED NOT NULL, PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.create_parent(''t.big'', ''id'', ''id'', ''10000000000'', 1)', 'create_parent BIGINT, interval 1e10');
CALL tap.partitions_are('t', 'big', 'p0,p10000000000,pmax', 'BIGINT: initial layout');
CALL tap.partition_bound_is('t', 'big', 'p10000000000', '20000000000', 'BIGINT: bound above 2^32');
CALL tap.lives_ok('CALL partman.create_parent(''t.u'', ''id'', ''id'', ''4294967296'', 2)', 'create_parent BIGINT UNSIGNED, interval 2^32');
CALL tap.partitions_are('t', 'u', 'p0,p4294967296,p8589934592,pmax', 'UNSIGNED: initial layout');
CALL tap.partition_bound_is('t', 'u', 'p8589934592', '12884901888', 'UNSIGNED: bound above 2^32');

INSERT INTO t.big (id) VALUES (4294967295), (4294967296), (9999999999), (10000000000), (25000000000);
INSERT INTO t.u (id) VALUES (4294967295), (4294967296), (10000000000);
CALL tap.partition_rows_is('t', 'big', 'p0', 3, 'BIGINT: 2^32 - 1, 2^32 and 1e10 - 1 in p0');
CALL tap.partition_rows_is('t', 'big', 'p10000000000', 1, 'BIGINT: 1e10 in the second');
CALL tap.partition_rows_is('t', 'big', 'pmax', 1, 'BIGINT: 2.5e10 in pmax');
CALL tap.partition_rows_is('t', 'u', 'p0', 1, 'UNSIGNED: 2^32 - 1 in p0');
CALL tap.partition_rows_is('t', 'u', 'p4294967296', 1, 'UNSIGNED: 2^32 starts the second');

CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance');
CALL tap.log_count_is('t.big', 'check_pmax', 'alert', 1, 'BIGINT: pmax alert');
CALL tap.partitions_are('t', 'big', 'p0,p10000000000,p20000000000,p30000000000,pmax', 'BIGINT: layout covers 2.5e10');
CALL tap.partition_rows_is('t', 'big', 'p20000000000', 1, 'BIGINT: row moved out of pmax');
CALL tap.partitions_are('t', 'u', 'p0,p4294967296,p8589934592,p12884901888,p17179869184,pmax', 'UNSIGNED: premake from MAX = 1e10');
CALL tap.partition_bound_is('t', 'u', 'p17179869184', '21474836480', 'UNSIGNED: last bound');

CALL tap.finish();
