-- convert_cutover refusals, each before any change: a source table with a foreign key (from or to it), columns that
-- differ, a table that is not managed, the same table twice, two schemas, bad options, an old table that exists, an old
-- name over 64 characters (and the option old_name that fixes it), a call repeated after the conversion is done.
-- Plan: 17 assertions.
CALL tap.plan(17);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.parent (id BIGINT NOT NULL PRIMARY KEY) ENGINE = InnoDB;
INSERT INTO t.parent VALUES (1);
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, parent_id BIGINT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id),
  CONSTRAINT fk_ev_parent FOREIGN KEY (parent_id) REFERENCES t.parent (id)) ENGINE = InnoDB;
INSERT INTO t.ev (parent_id, created_at) VALUES (1, '2026-11-09 10:00:00');
CREATE TABLE t.ev_new (id BIGINT NOT NULL AUTO_INCREMENT, parent_id BIGINT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', NULL);

-- a foreign key from the source
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', NULL)', '^partman: t.ev has a foreign key', 'a source with a foreign key is refused');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '0', 'ev is untouched');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new''', '1', 'ev_new is untouched');
-- a foreign key to the source
ALTER TABLE t.ev DROP FOREIGN KEY fk_ev_parent;
CREATE TABLE t.child (id BIGINT NOT NULL PRIMARY KEY, ev_id BIGINT NULL, CONSTRAINT fk_child_ev FOREIGN KEY (ev_id) REFERENCES t.ev (id)) ENGINE = InnoDB;
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', NULL)', '^partman: t.ev has a foreign key', 'a source referenced by a foreign key is refused');
DROP TABLE t.child;

-- columns that differ
ALTER TABLE t.ev_new ADD COLUMN extra INT NULL;
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', NULL)', '^partman: the table and its new table do not have the same columns', 'a new table with another column is refused');
ALTER TABLE t.ev_new DROP COLUMN extra;
CALL tap.lives_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', ''{"checksum": false}'')', 'convert_verify agrees on the repaired pair');

-- not managed, missing, the same table, two schemas
CREATE TABLE t.plain2 LIKE t.ev_new;
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.plain2'', NULL)', '^partman: not managed: t.plain2', 'a new table that is not managed is refused');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.nope'', NULL)', '^partman: not managed: t.nope', 'a missing new table is refused');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev'', NULL)', '^partman: the table and its new table are the same table', 'the same table twice');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''u.ev_new'', NULL)', '^partman: the table and its new table must be in the same schema', 'two schemas');

-- bad options
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"auto_increment_margin": -1}'')', '^partman: option auto_increment_margin must be an integer', 'a negative margin');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"lock_wait_timeout": 0}'')', '^partman: option lock_wait_timeout must be an integer', 'lock_wait_timeout 0');

-- an old table that exists
CREATE TABLE t.ev_old (x INT);
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"dry_run": true}'')', '^partman: table already exists: t.ev_old', 'ev_old in the way: refused, also in a dry run');
DROP TABLE t.ev_old;

-- a table name of 61 characters: its _old name would have 65
CREATE TABLE t.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id));
INSERT INTO t.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa (created_at) VALUES ('2026-11-09 10:00:00');
CREATE TABLE t.big_new LIKE t.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa;
ALTER TABLE t.big_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.big_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.big_new', 't.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', NULL);
CALL tap.throws_ok('CALL partman.convert_cutover(''t.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'', ''t.big_new'', NULL)', '^partman: the old table name is too long', 'a name whose _old is over 64 characters is refused');
CALL tap.lives_ok('CALL partman.convert_cutover(''t.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'', ''t.big_new'', ''{"old_name": "big_old"}'')', 'option old_name fixes it');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''big_old''', '1', 'the old table has the name asked for');
-- a call repeated after it is done
CALL tap.throws_ok('CALL partman.convert_cutover(''t.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'', ''t.big_new'', ''{"old_name": "big_old"}'')', '^partman: already converted', 'a repeated call says it is already converted');

CALL tap.finish();
