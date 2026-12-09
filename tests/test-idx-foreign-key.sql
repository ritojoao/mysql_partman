-- Foreign keys and partitioning exclude each other in MySQL and MariaDB (server error 1506, both directions).
-- The product refuses a table with a foreign key (create_parent, create_partition) with a "partman: " message, and the
-- server refuses to add one to a table the product already manages. docs/faq.md says so ("Why are foreign keys not supported?").
CALL tap.plan(13);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
SET @is_mariadb = (SELECT VERSION() LIKE '%MariaDB%');

CREATE TABLE t.parent (id BIGINT NOT NULL PRIMARY KEY);
CREATE TABLE t.child (id BIGINT NOT NULL, created_at DATETIME NOT NULL, parent_id BIGINT NOT NULL,
  PRIMARY KEY (id, created_at), KEY ix_parent (parent_id), CONSTRAINT fk_child_parent FOREIGN KEY (parent_id) REFERENCES t.parent (id));

-- server: partitioning a table that has an FK (as child) is error 1506
CALL tap._run('ALTER TABLE t.child PARTITION BY RANGE COLUMNS(created_at) (PARTITION p0 VALUES LESS THAN (''2027-01-01''), PARTITION pmax VALUES LESS THAN (MAXVALUE))', @e, @m);
-- MariaDB reports this one as 1217 (a foreign key constraint fails), MySQL as 1506 (ER_FOREIGN_KEY_ON_PARTITIONED)
CALL tap.is(@e, IF(@is_mariadb, '1217', '1506'), 'server: partitioning a table with a foreign key is refused (MySQL 1506, MariaDB 1217)');
-- server: partitioning the referenced table is refused too
CREATE TABLE t.pp (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap._run('CREATE TABLE t.fkpart (id BIGINT NOT NULL, created_at DATETIME NOT NULL, other BIGINT NOT NULL, PRIMARY KEY (id, created_at), CONSTRAINT fk_x FOREIGN KEY (other) REFERENCES t.parent (id))
  PARTITION BY RANGE COLUMNS(created_at) (PARTITION p0 VALUES LESS THAN (''2027-01-01''))', @e, @m);
CALL tap.is(@e, '1506', 'server: CREATE TABLE with FOREIGN KEY and PARTITION BY is error 1506');

-- product: child side
CALL tap._run('CALL partman.create_parent(''t.child'', ''created_at'', ''time'', ''1 day'', 3)', @e, @m);
CALL tap.is(@e, '1644', 'create_parent on a table with a foreign key: user-defined error');
CALL tap.matches(@m, '^partman: .*foreign key', 'create_parent: "partman: " message that names the foreign key');
CALL tap._run('CALL partman.create_partition(''t.child'', ''created_at'', ''1 day'', NULL)', @e, @m);
CALL tap.matches(@m, '^partman: .*foreign key', 'create_partition: same message');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''child'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'the child table stays unpartitioned');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS WHERE CONSTRAINT_SCHEMA = ''t'' AND CONSTRAINT_NAME = ''fk_child_parent''',
                  '1', 'and keeps its foreign key');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''child''', '0', 'no config row left behind');

-- product: referenced side (a table that other tables point to)
CREATE TABLE t.ref (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.pointing (id BIGINT NOT NULL PRIMARY KEY, ref_id BIGINT NOT NULL, ref_at DATETIME NOT NULL, KEY ix_ref (ref_id, ref_at),
  CONSTRAINT fk_pointing_ref FOREIGN KEY (ref_id, ref_at) REFERENCES t.ref (id, created_at));
CALL tap._run('CALL partman.create_parent(''t.ref'', ''created_at'', ''time'', ''1 day'', 3)', @e, @m);
CALL tap.matches(@m, '^partman: .*foreign key', 'create_parent on a referenced table: "partman: " message');

-- a managed table: the server refuses to add a foreign key later (error 1506), nothing changes
CREATE TABLE t.target (id BIGINT NOT NULL PRIMARY KEY);
CREATE TABLE t.events (id BIGINT NOT NULL, created_at DATETIME NOT NULL, target_id BIGINT NULL, PRIMARY KEY (id, created_at), KEY ix_t (target_id));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CALL tap._run('ALTER TABLE t.events ADD CONSTRAINT fk_ev FOREIGN KEY (target_id) REFERENCES t.target (id)', @e, @m);
CALL tap.is(@e, '1506', 'server: ADD FOREIGN KEY on a managed table is error 1506');
CALL tap._run('ALTER TABLE t.pointing ADD CONSTRAINT fk_to_events FOREIGN KEY (ref_id, ref_at) REFERENCES t.events (id, created_at)', @e, @m);
-- MariaDB reports it as errno 150 (cannot add foreign key), MySQL as 1506
CALL tap.is(@e, IF(@is_mariadb, '150', '1506'), 'server: a foreign key that points to a managed table is refused (MySQL 1506, MariaDB 150)');
CALL tap.partition_count_is('t', 'events', 5, 'the managed table is untouched (4 days + pmax)');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance still runs');

CALL tap.finish();
