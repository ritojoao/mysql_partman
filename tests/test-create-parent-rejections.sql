-- create_parent rejects what it cannot manage
CALL tap.plan(12);

CREATE TABLE t.full (id INT PRIMARY KEY);
INSERT INTO t.full VALUES (1);
CALL tap.throws_ok('CALL partman.create_parent(''t.full'', ''id'', ''id'', ''10'', 1)', 'not empty', 'non-empty table');

CREATE TABLE t.nopmax (id INT NOT NULL PRIMARY KEY)
  PARTITION BY RANGE COLUMNS (id) (PARTITION p0 VALUES LESS THAN (100));
CALL tap.throws_ok('CALL partman.create_parent(''t.nopmax'', ''id'', ''id'', ''100'', 1)', 'pmax', 'no pmax');

CREATE TABLE t.hashed (id INT NOT NULL PRIMARY KEY) PARTITION BY HASH (id) PARTITIONS 2;
CALL tap.throws_ok('CALL partman.create_parent(''t.hashed'', ''id'', ''id'', ''100'', 1)', 'RANGE COLUMNS', 'HASH partitioned');

CREATE TABLE t.parent (id INT PRIMARY KEY);
CREATE TABLE t.child (id INT PRIMARY KEY, parent_id INT, FOREIGN KEY (parent_id) REFERENCES t.parent (id));
CALL tap.throws_ok('CALL partman.create_parent(''t.child'', ''id'', ''id'', ''10'', 1)', 'foreign key', 'foreign key');
CALL tap.throws_ok('CALL partman.create_parent(''t.parent'', ''id'', ''id'', ''10'', 1)', 'foreign key', 'referenced by a foreign key');

CREATE TABLE t.uk (id INT PRIMARY KEY, created_at DATETIME NOT NULL);
CALL tap.throws_ok('CALL partman.create_parent(''t.uk'', ''created_at'', ''time'', ''1 day'', 1)',
                   'PRIMARY KEY must include', 'unique key without the column');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''uk''', '0', 'no config left behind');

CREATE TABLE t.ts (id INT NOT NULL, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.throws_ok('CALL partman.create_parent(''t.ts'', ''created_at'', ''time'', ''1 day'', 1)', 'DATE or DATETIME', 'TIMESTAMP column');
CALL tap.throws_ok('CALL partman.create_parent(''t.uk'', ''created_at'', ''time'', ''1 fortnight'', 1)', 'invalid time interval', 'bad interval');
CALL tap.throws_ok('CALL partman.create_parent(''events'', ''created_at'', ''time'', ''1 day'', 1)', 'schema-qualified', 'unqualified name');

CREATE TABLE t.managed (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.managed', 'created_at', 'time', '1 day', 1);
CALL tap.throws_ok('CALL partman.create_parent(''t.managed'', ''created_at'', ''time'', ''1 day'', 1)', 'already managed', 'already managed');
CALL tap.throws_ok('CALL partman.run_maintenance_table(''t.nope'', NULL, FALSE)', 'not managed', 'maintenance on unknown table');

CALL tap.finish();
