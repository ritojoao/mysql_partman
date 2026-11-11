-- control column is a STORED generated column (DATE from a DATETIME, INT from an expression): create_parent,
-- premake, rows in the right partitions, retention by DROP and by EXCHANGE; refusals that stay clear
CALL tap.plan(38);
CALL tap.set_now('2026-11-10 12:00:00');

-- time: created_day = DATE(created_at), part of the primary key
-- MariaDB refuses NOT NULL on a generated column (the PRIMARY KEY makes it NOT NULL there), so the DDL is per server
CALL tap.exec_mysql('CREATE TABLE t.gen_time (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  created_day DATE GENERATED ALWAYS AS (DATE(created_at)) STORED NOT NULL, note VARCHAR(20),
  PRIMARY KEY (id, created_day))');
CALL tap.exec_mariadb('CREATE TABLE t.gen_time (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  created_day DATE GENERATED ALWAYS AS (DATE(created_at)) STORED, note VARCHAR(20),
  PRIMARY KEY (id, created_day))');
CALL tap.query_is('SELECT EXTRA LIKE ''%STORED GENERATED%'' FROM information_schema.COLUMNS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''gen_time'' AND COLUMN_NAME = ''created_day''',
                  '1', 'the control column is a stored generated column');
CALL tap.lives_ok('CALL partman.create_parent(''t.gen_time'', ''created_day'', ''time'', ''1 day'', 3)', 'create_parent on the generated column');
CALL tap.partitions_are('t', 'gen_time', 'p20261110,p20261111,p20261112,p20261113,pmax', 'initial layout');
CALL tap.partition_bound_is('t', 'gen_time', 'p20261110', '''2026-11-11''', 'first bound is a DATE literal');
CALL tap.partition_bound_is('t', 'gen_time', 'p20261113', '''2026-11-14''', 'last bound');
CALL tap.query_is('SELECT control_type FROM partman.part_config WHERE table_name = ''gen_time''', 'date', 'control_type date');

INSERT INTO t.gen_time (created_at, note) VALUES
  ('2026-11-10 08:00:00', 'a'), ('2026-11-11 23:59:59', 'b'), ('2026-11-12 00:00:00', 'c'),
  ('2026-11-13 18:30:00', 'd'), ('2026-11-13 19:00:00', 'e');
CALL tap.query_is('SELECT GROUP_CONCAT(created_day ORDER BY id) FROM t.gen_time',
                  '2026-11-10,2026-11-11,2026-11-12,2026-11-13,2026-11-13', 'the column is computed on insert');
CALL tap.partition_rows_is('t', 'gen_time', 'p20261110', 1, 'row of the 10th');
CALL tap.partition_rows_is('t', 'gen_time', 'p20261111', 1, 'last second of the 11th');
CALL tap.partition_rows_is('t', 'gen_time', 'p20261112', 1, 'first second of the 12th');
CALL tap.partition_rows_is('t', 'gen_time', 'p20261113', 2, 'two rows of the 13th');
CALL tap.partition_rows_is('t', 'gen_time', 'pmax', 0, 'pmax empty');

-- premake from now (infinite_time_partitions): 12th + 3 more
CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.gen_time'', NULL, FALSE)', 'maintenance');
CALL tap.partitions_are('t', 'gen_time', 'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,pmax', 'premake added two');
CALL tap.partition_bound_is('t', 'gen_time', 'p20261115', '''2026-11-16''', 'new bound');
INSERT INTO t.gen_time (created_at, note) VALUES ('2026-11-15 10:00:00', 'f');
CALL tap.partition_rows_is('t', 'gen_time', 'p20261115', 1, 'row lands in a partition made by maintenance');

-- retention by DROP: cut = 2026-11-11 12:00, p20261110 (bound 11-11 00:00) expired
UPDATE partman.part_config SET retention = '1 day', retention_keep_table = 0 WHERE table_name = 'gen_time';
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'gen_time', 'p20261111,p20261112,p20261113,p20261114,p20261115,pmax', 'p20261110 dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.gen_time', '5', 'its row is gone');

-- retention by EXCHANGE: the archive table is a copy with the generated column
UPDATE partman.part_config SET retention_keep_table = 1 WHERE table_name = 'gen_time';
CALL tap.set_now('2026-11-13 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'gen_time', 'p20261112,p20261113,p20261114,p20261115,p20261116,pmax', 'p20261111 archived, premake went on');
CALL tap.has_table('t', 'gen_time_p20261111', 'archive table');
CALL tap.query_is('SELECT COUNT(*) FROM t.gen_time_p20261111', '1', 'with the row of the 11th');
CALL tap.log_count_is('t.gen_time', NULL, 'error', 0, 'no error logged');

-- integer: bucket = id DIV 2, interval 100 in the bucket
CALL tap.exec_mysql('CREATE TABLE t.gen_id (id BIGINT NOT NULL, bucket INT GENERATED ALWAYS AS (id DIV 2) STORED NOT NULL,
  PRIMARY KEY (id, bucket))');
CALL tap.exec_mariadb('CREATE TABLE t.gen_id (id BIGINT NOT NULL, bucket INT GENERATED ALWAYS AS (id DIV 2) STORED,
  PRIMARY KEY (id, bucket))');
CALL tap.lives_ok('CALL partman.create_parent(''t.gen_id'', ''bucket'', ''id'', ''100'', 2)', 'create_parent on an integer generated column');
CALL tap.partitions_are('t', 'gen_id', 'p0,p100,p200,pmax', 'id layout');
CALL tap.query_is('SELECT control_type FROM partman.part_config WHERE table_name = ''gen_id''', 'int', 'control_type int');
INSERT INTO t.gen_id (id) VALUES (1), (250), (399), (400);
CALL tap.partition_rows_is('t', 'gen_id', 'p0', 1, 'id 1 is bucket 0');
CALL tap.partition_rows_is('t', 'gen_id', 'p100', 2, 'ids 250 and 399 are buckets 125 and 199');
CALL tap.partition_rows_is('t', 'gen_id', 'p200', 1, 'id 400 is bucket 200');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.gen_id'', NULL, FALSE)', 'id maintenance');
CALL tap.partitions_are('t', 'gen_id', 'p0,p100,p200,p300,p400,pmax', 'premake from MAX(bucket) = 200');
CALL tap.partition_bound_is('t', 'gen_id', 'p400', '500', 'last id bound');
UPDATE partman.part_config SET retention = '100', retention_keep_table = 0 WHERE table_name = 'gen_id';
CALL partman.run_maintenance_table('t.gen_id', NULL, FALSE);
CALL tap.partitions_are('t', 'gen_id', 'p100,p200,p300,p400,pmax', 'id retention dropped p0');
CALL tap.query_is('SELECT COUNT(*) FROM t.gen_id', '3', 'rows of bucket 0 gone');

-- refusals: a generated column that is nullable, and one outside the primary key
CALL tap.exec_mysql('CREATE TABLE t.gen_null (id BIGINT NOT NULL, d DATETIME NOT NULL,
  dd DATE GENERATED ALWAYS AS (DATE(d)) STORED NULL, PRIMARY KEY (id))');
CALL tap.skip_mariadb(1, 'a generated column cannot be declared NULL or NOT NULL, so there is no nullable one to refuse');
CALL tap.throws_ok('CALL partman.create_parent(''t.gen_null'', ''dd'', ''time'', ''1 day'', 1)',
                   '^partman: dd is nullable; the control column must be NOT NULL$', 'nullable generated column');
CALL tap.exec_mysql('CREATE TABLE t.gen_pk (id BIGINT NOT NULL, d DATETIME NOT NULL,
  dd DATE GENERATED ALWAYS AS (DATE(d)) STORED NOT NULL, PRIMARY KEY (id))');
CALL tap.exec_mariadb('CREATE TABLE t.gen_pk (id BIGINT NOT NULL, d DATETIME NOT NULL,
  dd DATE GENERATED ALWAYS AS (DATE(d)) STORED, PRIMARY KEY (id))');
CALL tap.throws_ok('CALL partman.create_parent(''t.gen_pk'', ''dd'', ''time'', ''1 day'', 1)',
                   'PRIMARY KEY must include', 'generated column outside the primary key');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''gen_null'', ''gen_pk'')', '0', 'no config left behind');
CALL tap.query_is('SELECT COALESCE(MAX(PARTITION_NAME), ''none'') FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''gen_pk''', 'none', 'refused table not partitioned');

-- cleanup
DELETE FROM partman.part_config WHERE table_schema = 't' AND table_name IN ('gen_time', 'gen_id');
DROP TABLE IF EXISTS t.gen_time_p20261111, t.gen_time, t.gen_id, t.gen_null, t.gen_pk;
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME LIKE ''gen%''', '0', 'tables removed');

CALL tap.finish();
