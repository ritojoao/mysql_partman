-- option text_format: a CHAR/VARCHAR control column that holds a time as fixed-width text, RANGE COLUMNS on the
-- string. Formats datetime, yyyymmdd, compact, iso8601: bounds written, maintenance, rows in the right
-- partition, retention, the refusals, the dump and the adoption check of existing bounds.
CALL tap.plan(18);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
DROP DATABASE IF EXISTS ttxt;
CREATE DATABASE ttxt;

CREATE TABLE ttxt.t_dt  (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(19) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE ttxt.t_ymd (id BIGINT NOT NULL AUTO_INCREMENT, ts CHAR(8) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE ttxt.t_cmp (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(14) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE ttxt.t_iso (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(19) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE ttxt.t_ret (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(19) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE ttxt.t_rej (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(19) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE ttxt.t_short (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(10) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE ttxt.t_int (id BIGINT NOT NULL, ts INT NOT NULL, PRIMARY KEY (id, ts));

-- bounds of each format
CALL partman.create_partition('ttxt.t_dt', 'ts', '1 day', '{"premake": 2, "text_format": "datetime"}');
CALL tap.has_partition('ttxt', 't_dt', 'p20261110', 'datetime: DAY partition');
CALL tap.partition_bound_is('ttxt', 't_dt', 'p20261110', '''2026-11-11 00:00:00''', 'datetime: the bound is a quoted string');
CALL partman.create_partition('ttxt.t_ymd', 'ts', '1 day', '{"premake": 2, "text_format": "yyyymmdd"}');
CALL tap.partition_bound_is('ttxt', 't_ymd', 'p20261110', '''20261111''', 'yyyymmdd: CHAR(8) bound');
CALL partman.create_partition('ttxt.t_cmp', 'ts', '1 hour', '{"premake": 2, "text_format": "compact"}');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''ttxt'' AND TABLE_NAME = ''t_cmp'' AND PARTITION_DESCRIPTION = ''''''20261110130000''''''',
                  '1', 'compact: HOUR bound 20261110130000');
CALL partman.create_partition('ttxt.t_iso', 'ts', '1 day', '{"premake": 2, "text_format": "iso8601"}');
SET @ttxt_desc = (SELECT PARTITION_DESCRIPTION FROM information_schema.PARTITIONS
                   WHERE TABLE_SCHEMA = 'ttxt' AND TABLE_NAME = 't_iso' AND PARTITION_ORDINAL_POSITION = 1);
CALL tap.matches(@ttxt_desc, '^''2026-11-11T00:00:00''$', 'iso8601: the bound has a T');

-- rows and maintenance
INSERT INTO ttxt.t_dt (ts) VALUES ('2026-11-10 08:00:00'), ('2026-11-11 09:00:00');
CALL tap.set_now('2026-11-15 12:00:00');
CALL partman.run_maintenance();
CALL tap.partition_rows_is('ttxt', 't_dt', 'p20261111', 1, 'the 11-11 row sits in the 11-11 partition');
CALL tap.has_partition('ttxt', 't_dt', 'p20261115', 'maintenance created the partition of its day');

-- retention
CALL tap.set_now('2026-11-10 12:00:00');
CALL partman.create_partition('ttxt.t_ret', 'ts', '1 day', '{"premake": 2, "text_format": "datetime", "retention": "2 day", "retention_keep_table": 0}');
CALL tap.set_now('2026-11-15 12:00:00');
CALL partman.run_maintenance();
CALL tap.hasnt_partition('ttxt', 't_ret', 'p20261110', 'retention dropped the old partition');
CALL tap.log_count_is('ttxt.t_ret', 'retention', 'ok', 1, 'one DROP logged');

-- refusals
CALL tap.throws_ok('CALL partman.create_partition(''ttxt.t_int'', ''ts'', ''1 day'', ''{"text_format": "datetime"}'')',
                   'needs a CHAR or VARCHAR', 'INT column');
CALL tap.throws_ok('CALL partman.create_partition(''ttxt.t_short'', ''ts'', ''1 day'', ''{"text_format": "datetime"}'')',
                   'shorter than text_format datetime', 'VARCHAR(10) is too short for datetime');
CALL tap.throws_ok('CALL partman.create_partition(''ttxt.t_rej'', ''ts'', ''1 hour'', ''{"text_format": "date"}'')',
                   'text_format date cannot be partitioned by hours', 'date with HOUR');
CALL tap.throws_ok('CALL partman.create_partition(''ttxt.t_rej'', ''ts'', ''1 day'', ''{"text_format": "datetime", "epoch": "seconds"}'')',
                   'exclusive', 'text_format with epoch');
CALL tap.throws_ok('CALL partman.create_partition(''ttxt.t_rej'', ''ts'', ''1 day'', ''{"text_format": "datetime", "uuid": "v7"}'')',
                   '^partman: options text_format, epoch and uuid are exclusive', 'text_format with uuid');
CALL tap.throws_ok('CALL partman.create_partition(''ttxt.t_rej'', ''ts'', ''1 day'', ''{"text_format": "rfc"}'')',
                   'must be one of datetime', 'unknown value');
CALL tap.throws_ok('CALL partman.create_partition(''ttxt.t_rej'', ''ts'', ''1 day'', NULL)',
                   'text_format', 'VARCHAR without the option');

-- dump
CALL partman.dump_partitioned_table_definition('ttxt.t_dt');
SET @ttxt_dump = (SELECT statement FROM partman.partman_result WHERE kind = 'create_partition');
CALL tap.matches(@ttxt_dump, '"text_format": "datetime"', 'dump: text_format option');

-- adoption: every existing bound must be a string of the format
CREATE TABLE ttxt.t_bad (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(19) NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (
    PARTITION p1 VALUES LESS THAN ('2026-11-11 00:00:00'),
    PARTITION p2 VALUES LESS THAN ('garbage'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''ttxt.t_bad'', ''ts'', ''1 day'', ''{"text_format": "datetime"}'')',
                   'existing bound .garbage. does not match text_format datetime', 'adoption refuses a bound that is not in the format');

-- cleanup
DELETE FROM partman.part_config WHERE table_schema = 'ttxt';
DROP DATABASE ttxt;

CALL tap.finish();
