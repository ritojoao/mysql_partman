-- create_partition refuses a table that is not InnoDB and a table whose PRIMARY or UNIQUE key lacks the control
-- column or a subpartitioning column, also with dry_run.
CALL tap.plan(12);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.mi (id BIGINT NOT NULL, d DATE NOT NULL, PRIMARY KEY (id, d)) ENGINE=MyISAM;
CALL tap.throws_ok('CALL partman.create_partition(''t.mi'', ''d'', ''1 day'', NULL)',
                   '^partman: table must be InnoDB, engine is MyISAM', 'a MyISAM table is refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config', '0', 'the MyISAM table is not managed');

CREATE TABLE t.pk (id BIGINT NOT NULL, d DATE NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_partition(''t.pk'', ''d'', ''1 day'', ''{"dry_run": true}'')',
                   '^partman: A PRIMARY KEY must include all columns', 'dry_run: primary key without the control column');
INSERT INTO t.pk VALUES (1, '2026-11-09');
CALL tap.throws_ok('CALL partman.create_partition(''t.pk'', ''d'', ''1 day'', ''{"dry_run": true}'')',
                   '^partman: A PRIMARY KEY must include all columns', 'dry_run on a table with rows: the same');

CREATE TABLE t.uk (id BIGINT NOT NULL, d DATE NOT NULL, PRIMARY KEY (id, d), UNIQUE KEY uk_id (id));
CALL tap.throws_ok('CALL partman.create_partition(''t.uk'', ''d'', ''1 day'', ''{"dry_run": true}'')',
                   '^partman: A UNIQUE INDEX must include all columns', 'dry_run: unique key without the control column');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''dry_run''', '0', 'no dry run was approved');

CREATE TABLE t.good (id BIGINT NOT NULL, d DATE NOT NULL, PRIMARY KEY (id, d), UNIQUE KEY uk_d (D, id), KEY ix (id));
CALL tap.lives_ok('CALL partman.create_partition(''t.good'', ''D'', ''1 day'', ''{"dry_run": true}'')',
                  'keys that hold the column are accepted, whatever the letter case');
CALL tap.lives_ok('CALL partman.create_partition(''t.good'', ''d'', ''1 day'', NULL)', 'and the real call works');

-- the subpartitioning columns follow the same rule
CREATE TABLE t.sp (id BIGINT NOT NULL, x INT NOT NULL, d DATE NOT NULL, PRIMARY KEY (id, d));
CALL tap.throws_ok('CALL partman.create_partition(''t.sp'', ''d'', ''1 day'', ''{"dry_run": true, "sub_partition_method": "hash", "sub_partition_expr": "x", "sub_partitions": 2}'')',
                   '^partman: A PRIMARY KEY must include all columns', 'dry_run: primary key without the HASH column');
CALL tap.throws_ok('CALL partman.create_partition(''t.sp'', ''d'', ''1 day'', ''{"dry_run": true, "sub_partition_method": "key", "sub_partition_expr": "id, X", "sub_partitions": 2}'')',
                   '^partman: A PRIMARY KEY must include all columns', 'dry_run: primary key without a KEY column');
CALL tap.lives_ok('CALL partman.create_partition(''t.sp'', ''d'', ''1 day'', ''{"dry_run": true, "sub_partition_method": "hash", "sub_partition_expr": "`ID`", "sub_partitions": 2}'')',
                  'a HASH column that is in the key is accepted');
CALL tap.lives_ok('CALL partman.create_partition(''t.sp'', ''d'', ''1 day'', ''{"sub_partition_method": "key", "sub_partition_expr": "id", "sub_partitions": 2}'')',
                  'a KEY column that is in the key is accepted');

CALL tap.finish();
