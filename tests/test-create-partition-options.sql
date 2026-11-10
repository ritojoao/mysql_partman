-- create_partition: type from the column, every option accepted and stored, every rejection
CALL tap.plan(87);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.def (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.dated (id BIGINT NOT NULL AUTO_INCREMENT, d DATE NOT NULL, PRIMARY KEY (id, d));
CREATE TABLE t.ids (id BIGINT NOT NULL, note VARCHAR(20), PRIMARY KEY (id));
CREATE TABLE t.small (id INT NOT NULL, PRIMARY KEY (id));
CREATE TABLE t.everytime (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.everyid (id BIGINT NOT NULL, PRIMARY KEY (id));
CREATE TABLE t.rej (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.rid (id BIGINT NOT NULL, PRIMARY KEY (id));
CREATE TABLE t.txt (id BIGINT NOT NULL, name VARCHAR(20) NOT NULL, PRIMARY KEY (id, name));
CREATE TABLE t.ts (id INT NOT NULL, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.dbl (id INT NOT NULL, amount DOUBLE NOT NULL, PRIMARY KEY (id));
CREATE TABLE t.ei (id BIGINT NOT NULL AUTO_INCREMENT, ts INT NOT NULL, PRIMARY KEY (id, ts));

-- type derived from the column, NULL options = defaults
CALL tap.lives_ok('CALL partman.create_partition(''t.def'', ''created_at'', ''daily'', NULL)', 'DATETIME column, NULL options');
CALL tap.partitions_are('t', 'def', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'defaults: premake 4 from the current day');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_type, partition_interval, premake, offset_id, IFNULL(date_trunc_interval, ''NULL''),
                                  automatic_maintenance, infinite_time_partitions, IFNULL(retention, ''NULL''), retention_keep_table,
                                  retention_keep_index, IFNULL(retention_schema, ''NULL''), IFNULL(maintenance_order, ''NULL''))
                     FROM partman.part_config WHERE table_name = ''def''',
                  'time|1 day|4|0|NULL|1|1|NULL|1|1|NULL|NULL', 'defaults stored');
CALL tap.lives_ok('CALL partman.create_partition(''t.dated'', ''d'', ''1 week'', ''{}'')', 'DATE column, empty object');
CALL tap.query_is('SELECT partition_type FROM partman.part_config WHERE table_name = ''dated''', 'time', 'DATE column is time');
CALL tap.partition_bound_is('t', 'dated', 'p20261109', '''2026-11-16''', 'DATE bound has no time part');
CALL tap.lives_ok('CALL partman.create_partition(''t.ids'', ''id'', ''1000'', ''{"premake": 1}'')', 'BIGINT column');
CALL tap.query_is('SELECT partition_type FROM partman.part_config WHERE table_name = ''ids''', 'id', 'BIGINT column is id');
CALL tap.partitions_are('t', 'ids', 'p0,p1000,pmax', 'premake 1 from id 0');
CALL tap.lives_ok('CALL partman.create_partition(''t.small'', ''id'', ''10'', ''{"premake": 2}'')', 'INT column');
CALL tap.partitions_are('t', 'small', 'p0,p10,p20,pmax', 'INT layout');

-- every time key accepted and stored
CALL tap.lives_ok('CALL partman.create_partition(''t.everytime'', ''created_at'', ''1 day'',
  ''{"premake": 2, "start_partition": "2026-11-08", "date_trunc_interval": "week", "automatic_maintenance": "off",
     "infinite_time_partitions": false, "retention": "90 days", "retention_keep_table": false, "retention_keep_index": 0,
     "retention_schema": "t_archive", "maintenance_order": 5}'')', 'every time key accepted');
CALL tap.query_is('SELECT CONCAT_WS(''|'', premake, offset_id, date_trunc_interval, automatic_maintenance, infinite_time_partitions,
                                  retention, retention_keep_table, retention_keep_index, retention_schema, maintenance_order)
                     FROM partman.part_config WHERE table_name = ''everytime''',
                  '2|0|week|0|0|90 day|0|0|t_archive|5', 'every time key stored');
CALL tap.partition_count_is('t', 'everytime', 12, 'start 11-08 truncated to the Monday 11-02, through 11-12, plus pmax');
CALL tap.has_partition('t', 'everytime', 'p20261102', 'first partition on the Monday');
CALL tap.partition_bound_is('t', 'everytime', 'p20261112', '''2026-11-13 00:00:00''', 'last bound is current day + premake + 1');

-- every id key accepted and stored
CALL tap.lives_ok('CALL partman.create_partition(''t.everyid'', ''id'', ''1000'',
  ''{"premake": 1, "start_partition": 5000, "offset_id": 3, "automatic_maintenance": true, "infinite_time_partitions": true,
     "retention": 100000, "retention_keep_table": true, "retention_keep_index": true, "maintenance_order": null,
     "retention_schema": null}'')', 'every id key accepted');
CALL tap.query_is('SELECT CONCAT_WS(''|'', premake, offset_id, IFNULL(date_trunc_interval, ''NULL''), automatic_maintenance,
                                  infinite_time_partitions, retention, retention_keep_table, retention_keep_index,
                                  IFNULL(retention_schema, ''NULL''), IFNULL(maintenance_order, ''NULL''))
                     FROM partman.part_config WHERE table_name = ''everyid''',
                  '1|3|NULL|1|1|100000|1|1|NULL|NULL', 'every id key stored');
CALL tap.partitions_are('t', 'everyid', 'p4003,p5003,pmax', 'start 5000 aligned down to 3 + 4 * 1000');
CALL tap.partition_bound_is('t', 'everyid', 'p5003', '6003', 'last bound');

-- value forms
CREATE TABLE t.forms (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_partition(''t.forms'', ''created_at'', ''1 day'',
  ''{"automatic_maintenance": "OFF", "date_trunc_interval": "Quarter", "start_partition": "2026-11-09 17:45:00", "retention": "weekly"}'')',
  'on/off in any case, quarter in any case, datetime start, alias retention');
CALL tap.query_is('SELECT CONCAT_WS(''|'', automatic_maintenance, date_trunc_interval, retention) FROM partman.part_config WHERE table_name = ''forms''',
                  '0|quarter|1 week', 'normalized forms stored');
CALL tap.has_partition('t', 'forms', 'p20261001', 'quarter truncation starts on October 1st');

-- epoch: none is the default, an unsigned INT holds seconds up to 2100
CREATE TABLE t.en (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.eu (id BIGINT NOT NULL AUTO_INCREMENT, ts INT UNSIGNED NOT NULL, PRIMARY KEY (id, ts));
CALL tap.lives_ok('CALL partman.create_partition(''t.en'', ''created_at'', ''1 day'', ''{"epoch": "none"}'')', 'epoch none on a DATETIME column');
CALL tap.lives_ok('CALL partman.create_partition(''t.eu'', ''ts'', ''1 day'', ''{"epoch": "seconds"}'')', 'epoch seconds on an unsigned INT column');

-- rejections
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''[1, 2]'')', '^partman: options must be a JSON object', 'array');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''"premake"'')', '^partman: options must be a JSON object', 'string');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''4'')', '^partman: options must be a JSON object', 'number');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''null'')', '^partman: options must be a JSON object', 'JSON null');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"bogus": 1}'')', '^partman: unknown option bogus', 'unknown key');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"Premake": 1}'')', '^partman: unknown option Premake', 'keys are case sensitive');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"epoch": "fortnights"}'')',
                   '^partman: option epoch must be one of', 'epoch unknown unit');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"epoch": 5}'')',
                   '^partman: option epoch must be one of', 'epoch as number');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"epoch": "seconds"}'')',
                   '^partman: option epoch needs an integer column', 'epoch on a DATETIME column');
CALL tap.throws_ok('CALL partman.create_partition(''t.ei'', ''ts'', ''1 day'', ''{"epoch": "milliseconds"}'')',
                   '^partman: option epoch: milliseconds values up to the year 2100 .* do not fit a int column', 'INT too small for milliseconds');
CALL tap.throws_ok('CALL partman.create_partition(''t.ei'', ''ts'', ''1 day'', ''{"epoch": "nanoseconds"}'')',
                   '^partman: option epoch: nanoseconds values up to the year 2100 .* do not fit', 'INT too small for nanoseconds');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"pmax": false}'')',
                   '^partman: option pmax is not available in this version', 'pmax is for a later version');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"allow_copy": true}'')',
                   '^partman: option allow_copy is not available in this version', 'allow_copy is for a later version');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"premake": 0}'')', '^partman: option premake', 'premake 0');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"premake": -1}'')', '^partman: option premake', 'premake negative');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"premake": "4"}'')', '^partman: option premake', 'premake as string');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"premake": 2.5}'')', '^partman: option premake', 'premake fractional');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"premake": 8001}'')', '^partman: option premake', 'premake too large');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"start_partition": 5}'')', '^partman: option start_partition', 'time start as integer');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"start_partition": "yesterday"}'')', '^partman: option start_partition', 'time start as text');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"start_partition": "2026-02-30"}'')', '^partman: option start_partition', 'time start: no such day');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"start_partition": "1969-12-31"}'')', '^partman: option start_partition', 'time start before 1970');
CALL tap.throws_ok('CALL partman.create_partition(''t.rid'', ''id'', ''1000'', ''{"start_partition": "2026-11-01"}'')', '^partman: option start_partition', 'id start as text');
CALL tap.throws_ok('CALL partman.create_partition(''t.rid'', ''id'', ''1000'', ''{"start_partition": 1.5}'')', '^partman: option start_partition', 'id start fractional');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"offset_id": 1}'')', '^partman: option offset_id', 'offset_id on a time table');
CALL tap.throws_ok('CALL partman.create_partition(''t.rid'', ''id'', ''1000'', ''{"offset_id": 1000}'')', '^partman: option offset_id', 'offset_id equal to the interval');
CALL tap.throws_ok('CALL partman.create_partition(''t.rid'', ''id'', ''1000'', ''{"offset_id": -1}'')', '^partman: option offset_id', 'offset_id negative');
CALL tap.throws_ok('CALL partman.create_partition(''t.rid'', ''id'', ''1000'', ''{"offset_id": "1"}'')', '^partman: option offset_id', 'offset_id as string');
CALL tap.throws_ok('CALL partman.create_partition(''t.rid'', ''id'', ''1000'', ''{"date_trunc_interval": "month"}'')', '^partman: option date_trunc_interval', 'date_trunc_interval on an id table');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"date_trunc_interval": "fortnight"}'')', '^partman: option date_trunc_interval', 'date_trunc_interval unknown unit');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"date_trunc_interval": "hour"}'')', '^partman: option date_trunc_interval', 'date_trunc_interval hour');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"date_trunc_interval": 7}'')', '^partman: option date_trunc_interval', 'date_trunc_interval number');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 month'', ''{"date_trunc_interval": "week"}'')', '^partman: option date_trunc_interval .*finer', 'date_trunc_interval finer than the interval');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"automatic_maintenance": "maybe"}'')', '^partman: option automatic_maintenance', 'automatic_maintenance text');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"automatic_maintenance": 2}'')', '^partman: option automatic_maintenance', 'automatic_maintenance 2');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"infinite_time_partitions": "yes"}'')', '^partman: option infinite_time_partitions', 'infinite_time_partitions text');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"infinite_time_partitions": null}'')', '^partman: option infinite_time_partitions', 'infinite_time_partitions null');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"retention": 90}'')', '^partman: option retention', 'time retention as number');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"retention": "garbage"}'')', '^partman: option retention: invalid time interval', 'time retention unparsable');
CALL tap.throws_ok('CALL partman.create_partition(''t.rid'', ''id'', ''1000'', ''{"retention": "90 day"}'')', '^partman: option retention', 'id retention as interval');
CALL tap.throws_ok('CALL partman.create_partition(''t.rid'', ''id'', ''1000'', ''{"retention": 0}'')', '^partman: option retention', 'id retention zero');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"retention_keep_table": "no"}'')', '^partman: option retention_keep_table', 'retention_keep_table text');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"retention_keep_index": 3}'')', '^partman: option retention_keep_index', 'retention_keep_index 3');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"retention_schema": 5}'')', '^partman: option retention_schema', 'retention_schema number');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"retention_schema": ""}'')', '^partman: option retention_schema', 'retention_schema empty');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"retention_schema": "no_such_schema"}'')', '^partman: option retention_schema.*not found', 'retention_schema missing');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"maintenance_order": "1"}'')', '^partman: option maintenance_order', 'maintenance_order text');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"maintenance_order": 1.5}'')', '^partman: option maintenance_order', 'maintenance_order fractional');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''created_at'', ''1 day'', ''{"maintenance_order": 3000000000}'')', '^partman: option maintenance_order', 'maintenance_order beyond INT');

-- column and table problems
CALL tap.throws_ok('CALL partman.create_partition(''t.txt'', ''name'', ''1 day'', NULL)', '^partman: column type varchar is not supported', 'VARCHAR column');
CALL tap.throws_ok('CALL partman.create_partition(''t.dbl'', ''amount'', ''1 day'', NULL)', '^partman: column type double is not supported.*DATE, DATETIME or TIMESTAMP', 'DOUBLE column');
CALL tap.throws_ok('CALL partman.create_partition(''t.rej'', ''nope'', ''1 day'', NULL)', '^partman: column not found', 'unknown column');
CALL tap.throws_ok('CALL partman.create_partition(''t.def'', ''created_at'', ''1 day'', NULL)', '^partman: already managed', 'already managed');
CALL tap.throws_ok('CALL partman.create_partition(''t.rid'', ''id'', ''1 day'', NULL)', '^partman: invalid id interval', 'time interval on an integer column');

-- nothing left behind by any rejection
CALL tap.partition_count_is('t', 'rej', 0, 'rejected time table untouched');
CALL tap.partition_count_is('t', 'rid', 0, 'rejected id table untouched');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''rej'', ''rid'', ''txt'', ''dbl'', ''ei'')', '0', 'no config row for a rejected table');
CALL tap.log_count_is('t.rej', NULL, NULL, 0, 'nothing logged for a rejected table');

-- start_partition has no meaning for a table that is already partitioned
CREATE TABLE t.adopt (id BIGINT NOT NULL, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS (id) (PARTITION p0 VALUES LESS THAN (100), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.adopt'', ''id'', ''100'', ''{"start_partition": 0}'')',
                   '^partman: option start_partition cannot be used', 'start_partition on an adopted table');
CALL tap.lives_ok('CALL partman.create_partition(''t.adopt'', ''id'', ''100'', ''{"premake": 1, "retention": 1000, "maintenance_order": 2}'')', 'other options on an adopted table');
CALL tap.query_is('SELECT CONCAT_WS(''|'', premake, retention, maintenance_order) FROM partman.part_config WHERE table_name = ''adopt''', '1|1000|2', 'adopted table keeps the options');
CALL tap.partitions_are('t', 'adopt', 'p0,p100,pmax', 'adoption ran maintenance once');

CALL tap.finish();
