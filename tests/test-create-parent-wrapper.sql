-- create_parent stays a thin wrapper over create_partition with the old behaviour
CALL tap.plan(15);
CALL tap.set_now('2026-11-10 12:00:00');

-- premake 0 is still allowed in create_parent
CREATE TABLE t.p0 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.p0', 'created_at', 'time', '1 day', 0);
CALL tap.partitions_are('t', 'p0', 'p20261110,pmax', 'premake 0 keeps only the current day');
CALL tap.query_is('SELECT premake FROM partman.part_config WHERE table_name = ''p0''', '0', 'premake 0 stored');

-- but not in create_partition
CREATE TABLE t.p0b (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.throws_ok('CALL partman.create_partition(''t.p0b'', ''created_at'', ''1 day'', ''{"premake": 0}'')',
                   '^partman: option premake must be an integer between 1 and 8000', 'create_partition needs premake >= 1');

-- NULL premake follows the setting
CREATE TABLE t.pn (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.pn', 'created_at', 'time', '1 day', NULL);
CALL tap.partitions_are('t', 'pn', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'default_premake = 4');
CALL tap.query_is('SELECT premake FROM partman.part_config WHERE table_name = ''pn''', '4', 'default stored');

-- same layout and same configuration as create_partition
CREATE TABLE t.a (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.b (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.a', 'created_at', 'time', 'weekly', 2);
CALL partman.create_partition('t.b', 'created_at', 'weekly', '{"premake": 2}');
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''a''',
                  'p20261109,p20261116,p20261123,pmax', 'create_parent layout');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS a JOIN information_schema.PARTITIONS b
                    ON a.PARTITION_NAME = b.PARTITION_NAME AND a.PARTITION_DESCRIPTION = b.PARTITION_DESCRIPTION
                   WHERE a.TABLE_SCHEMA = ''t'' AND a.TABLE_NAME = ''a'' AND b.TABLE_SCHEMA = ''t'' AND b.TABLE_NAME = ''b''',
                  '4', 'create_partition gives the same four partitions');
CALL tap.query_is('SELECT COUNT(DISTINCT CONCAT_WS(''|'', partition_type, partition_interval, offset_id, premake, infinite_time_partitions, automatic_maintenance, retention_keep_table, retention_keep_index, max_partitions_per_run))
                     FROM partman.part_config WHERE table_name IN (''a'', ''b'')',
                  '1', 'same configuration row apart from the name');

-- type check against the column
CREATE TABLE t.i (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_parent(''t.i'', ''id'', ''time'', ''1 day'', 1)', '^partman: time partitioning needs a DATE or DATETIME column', 'time on an integer');
CALL tap.throws_ok('CALL partman.create_parent(''t.a2'', ''created_at'', ''id'', ''1000'', 1)', '^partman: table not found', 'missing table');
CREATE TABLE t.d (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.throws_ok('CALL partman.create_parent(''t.d'', ''created_at'', ''id'', ''1000'', 1)', '^partman: id partitioning needs an integer column', 'id on a datetime');
CALL tap.throws_ok('CALL partman.create_parent(''t.d'', ''created_at'', ''bogus'', ''1 day'', 1)', '^partman: type must be', 'unknown type');
CALL tap.throws_ok('CALL partman.create_parent(''t.d'', ''created_at'', ''time'', ''1 day'', -1)', '^partman: premake must be >= 0', 'negative premake');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''d'', ''i'')', '0', 'failures register nothing');

-- id through create_parent
CREATE TABLE t.n (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_parent('t.n', 'id', 'id', '100', 1);
CALL tap.partitions_are('t', 'n', 'p0,p100,pmax', 'id table, premake 1');

CALL tap.finish();
