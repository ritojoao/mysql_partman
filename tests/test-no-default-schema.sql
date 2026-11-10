-- the API called from a default schema that is neither partman nor the table's schema: fully qualified
-- names are enough, and nothing is created in the schema the session sits in
CALL tap.plan(19);
CALL tap.set_now('2026-11-10 12:00:00');
DROP DATABASE IF EXISTS mpm_scratch_ds;
CREATE DATABASE mpm_scratch_ds;
USE mpm_scratch_ds;
-- DATABASE() inside a routine is the routine's schema: read it here and pass the value
SET @ds_before = DATABASE();
CALL tap.is(@ds_before, 'mpm_scratch_ds', 'default schema is the scratch one');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.items (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''1 day'', 2)', 'create_parent, time');
CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,pmax', 'time layout');
CALL tap.lives_ok('CALL partman.create_partition(''t.items'', ''id'', ''1000'', ''{"premake": 2}'')', 'create_partition, id');
CALL tap.partitions_are('t', 'items', 'p0,p1000,p2000,pmax', 'id layout');

INSERT INTO t.events (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-11 08:00:00'), ('2026-11-12 08:00:00');
INSERT INTO t.items (id) VALUES (1), (1500), (2500);
UPDATE partman.part_config SET retention = '1 day', retention_keep_table = 1, retention_schema = 't_archive'
 WHERE table_schema = 't' AND table_name = 'events';

-- premake, then retention by EXCHANGE into another schema (cut = 2026-11-11 12:00)
CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance');
CALL tap.partitions_are('t', 'events', 'p20261111,p20261112,p20261113,p20261114,pmax', 'time premake, p20261110 archived');
CALL tap.partitions_are('t', 'items', 'p0,p1000,p2000,p3000,p4000,pmax', 'id premake from MAX(id) = 2500');
CALL tap.has_table('t_archive', 'events_p20261110', 'archive table in the retention schema');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.events_p20261110', '1', 'with the row');
CALL tap.lives_ok('CALL partman.create_partition_time(''t.events'', ''2026-11-20 00:00:00'')', 'create_partition_time');
CALL tap.has_partition('t', 'events', 'p20261120', 'partition made up to the date asked for');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.items'', NULL, FALSE)', 'run_maintenance_table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions WHERE table_schema = ''t'' AND table_name = ''items''', '6', 'view partitions');
CALL tap.log_count_is(NULL, NULL, 'error', 0, 'no error logged');

-- the session never left the scratch schema, and nothing was created in it
SET @ds_after = DATABASE();
CALL tap.is(@ds_after, 'mpm_scratch_ds', 'default schema unchanged by the calls');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''mpm_scratch_ds''', '0', 'no table or view in the scratch schema');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = ''mpm_scratch_ds''', '0', 'no routine in the scratch schema');

-- cleanup
DELETE FROM partman.part_config WHERE table_schema = 't' AND table_name IN ('events', 'items');
DROP TABLE t_archive.events_p20261110;
DROP TABLE t.events, t.items;
DROP DATABASE mpm_scratch_ds;
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = ''mpm_scratch_ds''', '0', 'scratch schema removed');

CALL tap.finish();
