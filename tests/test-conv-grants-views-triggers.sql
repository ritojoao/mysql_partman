-- Huge-table conversion: what the swap RENAME TABLE t TO t_old, t_new TO t does to the objects around the table.
-- Followers of the NAME (they now act on the new table): table grants and views. Followers of the TABLE (they stay with
-- t_old): triggers and the foreign keys of other tables that point at it. A partitioned table cannot be the target of a
-- foreign key. The swap itself does not break the view. What the server does today is asserted here; a DBA has to
-- recreate the triggers on the new table and re-point or drop the foreign keys.
-- Plan: 22 assertions.
CALL tap.plan(22);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

DROP USER IF EXISTS 'conv_reader'@'%';
CREATE USER 'conv_reader'@'%' IDENTIFIED BY 'x';

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-08 10:00:00', 1), ('2026-11-09 10:00:00', 2), ('2026-11-09 11:00:00', 3);
CREATE VIEW t.v_ev AS SELECT id, created_at, v FROM t.ev;
CREATE TRIGGER t.trg_ev_bi BEFORE INSERT ON t.ev FOR EACH ROW SET NEW.v = NEW.v + 1000;
GRANT SELECT ON t.ev TO 'conv_reader'@'%';
CREATE TABLE t.child (cid INT NOT NULL PRIMARY KEY, ev_id BIGINT NOT NULL, CONSTRAINT fk_child_ev FOREIGN KEY (ev_id) REFERENCES t.ev (id));
INSERT INTO t.child VALUES (1, 1);

CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', NULL);
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '3', 'setup: copied');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = ''t'' AND EVENT_OBJECT_TABLE = ''ev_new''', '0',
                  'LIKE does not copy triggers: the new table has none');

RENAME TABLE t.ev TO t.ev_old, t.ev_new TO t.ev;
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-10 08:00:00', 4);

-- grants follow the name
CALL tap.query_is('SELECT GROUP_CONCAT(PRIVILEGE_TYPE) FROM information_schema.TABLE_PRIVILEGES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND GRANTEE LIKE ''%conv_reader%''',
                  'SELECT', 'the SELECT grant on t.ev now covers the new table');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLE_PRIVILEGES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_old'' AND GRANTEE LIKE ''%conv_reader%''',
                  '0', 'the old table (new name) has no grant');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '6',
                  'the grant target is the partitioned table: p20261108 to p20261112 and pmax');

-- views follow the name and keep working
CALL tap.query_is('SELECT COUNT(*) FROM t.v_ev', '4', 'the view reads the new table (3 copied rows and the row inserted after the swap)');
CALL tap.query_is('SELECT VIEW_DEFINITION LIKE ''%`t`.`ev`%'' AND VIEW_DEFINITION NOT LIKE ''%ev_old%'' FROM information_schema.VIEWS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''v_ev''',
                  '1', 'the view definition still names t.ev');
CALL tap.query_is('SELECT TABLE_COMMENT FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''v_ev''', 'VIEW', 'the view is not reported broken');
CALL tap.query_is('SELECT MAX(v) FROM t.v_ev', '4', 'a row written after the swap is visible through the view');
CALL tap.query_is('SELECT COUNT(*) FROM t.v_ev WHERE created_at >= ''2026-11-09''', '3', 'the view can be filtered by the partition column');

-- triggers follow the table
CALL tap.query_is('SELECT GROUP_CONCAT(EVENT_OBJECT_TABLE) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = ''t'' AND TRIGGER_NAME = ''trg_ev_bi''', 'ev_old',
                  'the trigger went with the old table, now named ev_old');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = ''t'' AND EVENT_OBJECT_TABLE = ''ev''', '0', 'the new table ev has no trigger');
CALL tap.query_is('SELECT v FROM t.ev WHERE created_at = ''2026-11-10 08:00:00''', '4', 'so the INSERT after the swap ran without the trigger (v stayed 4, not 1004)');
INSERT INTO t.ev_old (created_at, v) VALUES ('2026-11-10 09:00:00', 5);
CALL tap.query_is('SELECT v FROM t.ev_old WHERE created_at = ''2026-11-10 09:00:00''', '1005', 'the trigger still fires on ev_old');
DROP TRIGGER t.trg_ev_bi;
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = ''t''', '0', 'the trigger of ev_old dropped');
CREATE TRIGGER t.trg_ev_bi BEFORE INSERT ON t.ev FOR EACH ROW SET NEW.v = NEW.v + 1000;
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = ''t'' AND EVENT_OBJECT_TABLE = ''ev''', '1', 'the trigger can be recreated on the partitioned table');
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-10 10:00:00', 6);
CALL tap.query_is('SELECT v FROM t.ev WHERE created_at = ''2026-11-10 10:00:00''', '1006', 'and fires there');

-- foreign keys follow the table, and a partitioned table cannot take them
CALL tap.query_is('SELECT REFERENCED_TABLE_NAME FROM information_schema.KEY_COLUMN_USAGE WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''child'' AND CONSTRAINT_NAME = ''fk_child_ev''',
                  'ev_old', 'the foreign key of child now references ev_old');
CALL tap.throws_ok('ALTER TABLE t.child DROP FOREIGN KEY fk_child_ev, ADD CONSTRAINT fk_child_ev2 FOREIGN KEY (ev_id) REFERENCES t.ev (id)',
                   'oreign key', 'a foreign key to the partitioned table is refused by the server');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.KEY_COLUMN_USAGE WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''child'' AND REFERENCED_TABLE_NAME IS NOT NULL', '1',
                  'the refused ALTER left the foreign key in place');

-- a table with a foreign key cannot be partitioned in the first place
CREATE TABLE t.ev_fk (id BIGINT NOT NULL, created_at DATETIME NOT NULL, p INT NOT NULL, PRIMARY KEY (id, created_at), CONSTRAINT fk_ev_fk FOREIGN KEY (p) REFERENCES t.child (cid));
CALL tap.throws_ok('CALL partman.create_partition(''t.ev_fk'', ''created_at'', ''1 day'', ''{"premake": 2}'')', '^partman: .*oreign key', 'create_partition on a table with a foreign key: refused with a partman: prefix');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''ev_fk''', '0', 'and not managed');

DROP USER 'conv_reader'@'%';
CALL tap.finish();
