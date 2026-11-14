-- PK/UNIQUE without the partition column: the server refuses with error 1503, and the product says so with
-- a "partman: " message (create_parent, create_partition) and never lists such a key in check_unique.
-- Sources: MySQL manual "Partitioning Keys, Primary Keys, and Unique Keys"; error 1503 ER_UNIQUE_KEY_NEED_ALL_FIELDS_IN_PF.
CALL tap.plan(17);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.a (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, c2 INT NULL, payload VARCHAR(16),
  PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.a', 'created_at', 'time', '1 day', 3);

-- the server: an extra UNIQUE key or a PK without the partition column is error 1503
CALL tap._run('ALTER TABLE t.a ADD UNIQUE KEY uk_c2 (c2)', @e, @m);
CALL tap.is(@e, '1503', 'server: ADD UNIQUE without the control column is error 1503');
CALL tap.matches(@m, 'must include all columns in the table''s partitioning function', 'server: message names the partitioning function');
CALL tap._run('ALTER TABLE t.a DROP PRIMARY KEY, ADD PRIMARY KEY (id)', @e, @m);
CALL tap.is(@e, '1503', 'server: a PRIMARY KEY without the control column is error 1503');
CALL tap._run('ALTER TABLE t.a ADD UNIQUE KEY uk_ok (c2, created_at)', @e, @m);
CALL tap.is(@e, '0', 'server: a UNIQUE key that includes the control column is accepted');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''a'' AND INDEX_NAME = ''uk_c2''',
                  '0', 'the refused key left nothing behind');

-- the server refuses the same on CREATE TABLE ... PARTITION BY
CALL tap._run('CREATE TABLE t.srv (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS(created_at) (PARTITION p0 VALUES LESS THAN (''2026-01-01''))', @e, @m);
CALL tap.is(@e, '1503', 'server: CREATE TABLE with a PK that misses the partition column is error 1503');

-- the product: create_parent and create_partition raise a partman message, with the table left alone
CREATE TABLE t.c (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id));
CALL tap._run('CALL partman.create_parent(''t.c'', ''created_at'', ''time'', ''1 day'', 3)', @e, @m);
CALL tap.is(@e, '1644', 'create_parent: user-defined error (SQLSTATE 45000)');
CALL tap.matches(@m, '^partman: ', 'create_parent: message starts with "partman: "');
CALL tap.matches(@m, 'PRIMARY KEY must include', 'create_parent: message names the PRIMARY KEY rule');
CALL tap._run('CALL partman.create_partition(''t.c'', ''created_at'', ''1 day'', NULL)', @e, @m);
CALL tap.matches(@m, '^partman: .*PRIMARY KEY must include', 'create_partition: same message');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''c'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'the table stays unpartitioned');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''c''', '0', 'no config row left behind');

-- a UNIQUE key (not the PK) without the column
CREATE TABLE t.d (id BIGINT NOT NULL, created_at DATETIME NOT NULL, code VARCHAR(8) NOT NULL,
  PRIMARY KEY (id, created_at), UNIQUE KEY uk_code (code));
CALL tap._run('CALL partman.create_parent(''t.d'', ''created_at'', ''time'', ''1 day'', 3)', @e, @m);
CALL tap.matches(@m, '^partman: .*UNIQUE', 'create_parent: a UNIQUE key without the control column is refused with "partman: "');

-- check_unique never has a key without the control column to report: the server does not let one exist
CALL partman.check_unique('t.a');
CALL tap.query_is('SELECT GROUP_CONCAT(key_name ORDER BY key_name) FROM partman.partman_result', 'PRIMARY,uk_ok', 'check_unique lists the keys that exist');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE control_in_key = 0', '0',
                  'no key without the control column (the server refuses them with 1503)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE note LIKE ''unique only together with created_at:%''', '2',
                  'the note tells that uniqueness holds only together with the control column');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE key_columns = ''c2,created_at'' AND control_is_last = 1', '1',
                  'control column last in uk_ok');

CALL tap.finish();
