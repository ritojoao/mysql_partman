-- options time_encoder and time_decoder (partition method range_columns_custom): the control column holds a value
-- built from a time by a user function (a snowflake-style BIGINT, a base 36 VARCHAR), and the bounds, maintenance,
-- retention, dump and adoption follow that function. Checked: bounds written, rows in the right partition,
-- maintenance, retention, the raw bounds of the view partitions, _decode_bounds, the dump, the adoption check of
-- existing bounds and every refusal of the validation (pair, name, DETERMINISTIC, one parameter, round trip,
-- strictly increasing, exclusive options, column type, value does not fit the column), names longer than 40
-- characters, partition_data_proc method stage, show_partition_name and check_default.
CALL tap.plan(49);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
DROP DATABASE IF EXISTS tcus;
CREATE DATABASE tcus;

-- snowflake style: seconds since 2020-01-01 shifted by 22 bits (a BIGINT)
CREATE FUNCTION tcus.snow_enc(p_t DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL
  RETURN TIMESTAMPDIFF(SECOND, '2020-01-01 00:00:00', p_t) * 4194304;
CREATE FUNCTION tcus.snow_dec(p_v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN TIMESTAMPADD(SECOND, p_v DIV 4194304, '2020-01-01 00:00:00');
-- base 36 text of the Unix time, 8 characters (digits sort before letters in a binary collation)
CREATE FUNCTION tcus.b36_enc(p_t DATETIME) RETURNS VARCHAR(12) DETERMINISTIC NO SQL
  RETURN LPAD(CONV(TIMESTAMPDIFF(SECOND, '1970-01-01 00:00:00', p_t), 10, 36), 8, '0');
CREATE FUNCTION tcus.b36_dec(p_v VARCHAR(12)) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN TIMESTAMPADD(SECOND, CAST(CONV(p_v, 36, 10) AS UNSIGNED), '1970-01-01 00:00:00');
-- functions the validation must refuse
CREATE FUNCTION tcus.bad_nd(p_t DATETIME) RETURNS BIGINT NOT DETERMINISTIC NO SQL RETURN 1;
CREATE FUNCTION tcus.bad_two(p_t DATETIME, p_n INT) RETURNS BIGINT DETERMINISTIC NO SQL RETURN 1;
CREATE FUNCTION tcus.dec_enc(p_t DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL
  RETURN -TIMESTAMPDIFF(SECOND, '2020-01-01 00:00:00', p_t);
CREATE FUNCTION tcus.dec_dec(p_v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN TIMESTAMPADD(SECOND, -p_v, '2020-01-01 00:00:00');
CREATE FUNCTION tcus.off_dec(p_v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN TIMESTAMPADD(SECOND, p_v DIV 4194304 + 1, '2020-01-01 00:00:00');
-- breaks order inside a day: increasing across days, decreasing within one
CREATE FUNCTION tcus.rev_enc(p_t DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL
  RETURN TO_DAYS(p_t) * 100000 + (86399 - TIME_TO_SEC(p_t));
CREATE FUNCTION tcus.rev_dec(p_v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN FROM_DAYS(p_v DIV 100000) + INTERVAL (86399 - p_v MOD 100000) SECOND;
-- run-time failures of the user functions
CREATE FUNCTION tcus.null_enc(p_t DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL RETURN NULL;
CREATE FUNCTION tcus.long_enc(p_t DATETIME) RETURNS VARCHAR(60) DETERMINISTIC NO SQL RETURN REPEAT('a', 39);
-- 38 characters, one of them a quote: QUOTE() turns it into 41 characters with the two outer quotes
CREATE FUNCTION tcus.quote_enc(p_t DATETIME) RETURNS VARCHAR(60) DETERMINISTIC NO SQL RETURN CONCAT(REPEAT('a', 37), '''');
CREATE FUNCTION tcus.space_enc(p_t DATETIME) RETURNS VARCHAR(60) DETERMINISTIC NO SQL RETURN 'a b';
CREATE FUNCTION tcus.pct_enc(p_t DATETIME) RETURNS VARCHAR(60) DETERMINISTIC NO SQL RETURN 'a%b';
CREATE FUNCTION tcus.junk_enc(p_t DATETIME) RETURNS VARCHAR(60) DETERMINISTIC NO SQL RETURN '12abc';
CREATE FUNCTION tcus.zero_dec(p_v BIGINT) RETURNS VARCHAR(30) DETERMINISTIC NO SQL RETURN '0000-00-00 00:00:00';
-- a pair whose schema.function names are longer than 40 characters each
CREATE FUNCTION tcus.snowflake_encoder_with_a_rather_long_name_01(p_t DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL
  RETURN TIMESTAMPDIFF(SECOND, '2020-01-01 00:00:00', p_t) * 4194304;
CREATE FUNCTION tcus.snowflake_decoder_with_a_rather_long_name_01(p_v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN TIMESTAMPADD(SECOND, p_v DIV 4194304, '2020-01-01 00:00:00');

CREATE TABLE tcus.t_long (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE tcus.t_short (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(4) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE tcus.t_int  (id BIGINT NOT NULL AUTO_INCREMENT, ts INT NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE tcus.t_snow (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE tcus.t_b36  (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(12) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE tcus.t_ret  (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE tcus.t_rej  (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE tcus.t_rejs (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(40) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE tcus.t_dt  (id BIGINT NOT NULL AUTO_INCREMENT, ts DATETIME NOT NULL, PRIMARY KEY (id, ts));

-- bounds written
CALL partman.create_partition('tcus.t_snow', 'ts', '1 day',
  '{"premake": 2, "time_encoder": "tcus.snow_enc", "time_decoder": "tcus.snow_dec"}');
CALL tap.has_partition('tcus', 't_snow', 'p20261110', 'snowflake: DAY partition');
SET @tcus_have = (SELECT PARTITION_DESCRIPTION FROM information_schema.PARTITIONS
                   WHERE TABLE_SCHEMA = 'tcus' AND TABLE_NAME = 't_snow' AND PARTITION_ORDINAL_POSITION = 1);
CALL tap.is(@tcus_have, CAST(tcus.snow_enc('2026-11-11 00:00:00') AS CHAR), 'snowflake: the bound is the encoder of the boundary instant');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_method, time_encoder, time_decoder) FROM partman.part_config WHERE table_schema = ''tcus'' AND table_name = ''t_snow''',
                  'range_columns_custom|tcus.snow_enc|tcus.snow_dec', 'part_config keeps the method and both function names');
CALL partman.create_partition('tcus.t_b36', 'ts', '1 day',
  '{"premake": 2, "time_encoder": "tcus.b36_enc", "time_decoder": "tcus.b36_dec"}');
CALL tap.has_partition('tcus', 't_b36', 'p20261110', 'base 36 text: DAY partition');
SET @tcus_bound = CONCAT('''', tcus.b36_enc('2026-11-11 00:00:00'), '''');
CALL tap.partition_bound_is('tcus', 't_b36', 'p20261110', @tcus_bound, 'base 36 text: the bound is a quoted string');

-- rows, for the maintenance below
INSERT INTO tcus.t_snow (ts) VALUES (tcus.snow_enc('2026-11-10 08:00:00')), (tcus.snow_enc('2026-11-11 09:00:00'));
INSERT INTO tcus.t_b36 (ts) VALUES (tcus.b36_enc('2026-11-11 09:00:00'));
CALL partman.create_partition('tcus.t_ret', 'ts', '1 day',
  '{"premake": 2, "time_encoder": "tcus.snow_enc", "time_decoder": "tcus.snow_dec", "retention": "2 day", "retention_keep_table": 0}');

-- refusals of the validation
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.snow_enc"}'')',
                   'go together', 'an encoder without a decoder');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.snow_enc", "time_decoder": "tcus.snow_dec", "epoch": "seconds"}'')',
                   '^partman: options time_encoder, text_format, epoch and uuid are exclusive$', 'time_encoder with epoch');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.nope", "time_decoder": "tcus.snow_dec"}'')',
                   'is not a function', 'a function that does not exist');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.bad_nd", "time_decoder": "tcus.snow_dec"}'')',
                   'must be DETERMINISTIC', 'a function that is not DETERMINISTIC');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.bad_two", "time_decoder": "tcus.snow_dec"}'')',
                   'must take one parameter', 'a function with two parameters');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.dec_enc", "time_decoder": "tcus.dec_dec"}'')',
                   'not increasing', 'an encoder that goes down with time');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.rev_enc", "time_decoder": "tcus.rev_dec"}'')',
                   '^partman: time_encoder is not increasing at ', 'encoder that breaks order inside a day is refused');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.snow_enc", "time_decoder": "tcus.off_dec"}'')',
                   'round trip failed', 'a decoder that does not undo the encoder');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "snow_enc", "time_decoder": "tcus.snow_dec"}'')',
                   'must be schema.function', 'a name without a schema');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.snow_enc`(1); DROP", "time_decoder": "tcus.snow_dec"}'')',
                   'must be schema.function', 'a name with characters outside an identifier');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_dt'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.snow_enc", "time_decoder": "tcus.snow_dec"}'')',
                   'needs an integer or CHAR/VARCHAR column', 'a DATETIME column');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_short'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.b36_enc", "time_decoder": "tcus.b36_dec"}'')',
                   'does not fit the column', 'an encoder whose text is longer than the column');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_int'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.snow_enc", "time_decoder": "tcus.snow_dec"}'')',
                   'does not fit the column', 'an encoder whose integer is outside the range of an INT column');

CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": 5, "time_decoder": "tcus.snow_dec"}'')',
                   '^partman: option time_encoder must be a string schema.function', 'time_encoder given as a number');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.snow_enc", "time_decoder": true}'')',
                   '^partman: option time_decoder must be a string schema.function', 'time_decoder given as a boolean');

-- user functions that misbehave at run time
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.null_enc", "time_decoder": "tcus.snow_dec"}'')',
                   '^partman: time_encoder returned NULL', 'an encoder that returns NULL');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rejs'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.long_enc", "time_decoder": "tcus.b36_dec"}'')',
                   '^partman: time_encoder returned more than 38 characters', 'a text encoder that returns 39 characters');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rejs'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.quote_enc", "time_decoder": "tcus.b36_dec"}'')',
                   '^partman: time_encoder text does not fit 40 characters once quoted$', 'a text encoder whose 38 characters grow past 40 once quoted');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rejs'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.space_enc", "time_decoder": "tcus.b36_dec"}'')',
                   '^partman: time_encoder text must be 1-38', 'a text encoder that returns a space');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rejs'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.pct_enc", "time_decoder": "tcus.b36_dec"}'')',
                   '^partman: time_encoder text must be 1-38', 'a text encoder that returns a percent sign');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.junk_enc", "time_decoder": "tcus.snow_dec"}'')',
                   '^partman: time_encoder must return an integer', 'an integer encoder that returns 12abc');
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_rej'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.snow_enc", "time_decoder": "tcus.zero_dec"}'')',
                   '^partman: time_decoder returned an invalid datetime', 'a decoder that returns a zero date');

-- names longer than 40 characters
CALL tap.lives_ok('CALL partman.create_partition(''tcus.t_long'', ''ts'', ''1 day'', ''{"premake": 2, "time_encoder": "tcus.snowflake_encoder_with_a_rather_long_name_01", "time_decoder": "tcus.snowflake_decoder_with_a_rather_long_name_01"}'')',
                  'function names longer than 40 characters are accepted');
CALL tap.query_is('SELECT CONCAT_WS(''|'', time_encoder, time_decoder) FROM partman.part_config WHERE table_schema = ''tcus'' AND table_name = ''t_long''',
                  'tcus.snowflake_encoder_with_a_rather_long_name_01|tcus.snowflake_decoder_with_a_rather_long_name_01',
                  'part_config keeps the long names whole');

-- dump
CALL partman.dump_partitioned_table_definition('tcus.t_snow');
SET @tcus_dump = (SELECT statement FROM partman.partman_result WHERE kind = 'create_partition');
CALL tap.matches(@tcus_dump, '"time_encoder": "tcus.snow_enc"', 'dump: time_encoder option');
CALL tap.matches(@tcus_dump, '"time_decoder": "tcus.snow_dec"', 'dump: time_decoder option');

-- adoption: every existing bound must be one the encoder gives (0 and one day are)
CREATE TABLE tcus.t_ad (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (
    PARTITION p1 VALUES LESS THAN (362387865600),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''tcus.t_ad'', ''ts'', ''1 day'', ''{"dry_run": true, "time_encoder": "tcus.snow_enc", "time_decoder": "tcus.snow_dec"}'')',
                  'adoption accepts bounds the encoder gives');
CREATE TABLE tcus.t_bad (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (
    PARTITION p1 VALUES LESS THAN (12345),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_bad'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.snow_enc", "time_decoder": "tcus.snow_dec"}'')',
                   'does not match time_encoder', 'adoption refuses a bound the encoder does not give');
CREATE TABLE tcus.t_sub (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts)
  SUBPARTITION BY HASH (id) SUBPARTITIONS 2 (
    PARTITION p1 VALUES LESS THAN (362387865600),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''tcus.t_sub'', ''ts'', ''1 day'', ''{"time_encoder": "tcus.snow_enc", "time_decoder": "tcus.snow_dec"}'')',
                   '^partman: a table with subpartitions cannot be adopted with options time_encoder and time_decoder', 'adoption of a subpartitioned table is refused');

-- maintenance and retention
CALL tap.set_now('2026-11-15 12:00:00');
CALL partman.run_maintenance();
CALL tap.partition_rows_is('tcus', 't_snow', 'p20261111', 1, 'snowflake: the 11-11 row sits in the 11-11 partition');
CALL tap.has_partition('tcus', 't_snow', 'p20261115', 'snowflake: maintenance created the partition of its day');
CALL tap.hasnt_partition('tcus', 't_ret', 'p20261110', 'retention dropped the old partition');

-- the view shows the bounds as stored; status cannot decode them
SET @tcus_have = (SELECT upper_bound FROM partman.partitions
                   WHERE table_schema = 'tcus' AND table_name = 't_snow' AND `position` = 1);
CALL tap.is(@tcus_have, CAST(tcus.snow_enc('2026-11-11 00:00:00') AS CHAR), 'view partitions: the stored bound');
CALL tap.query_is('SELECT premade IS NULL FROM partman.status WHERE table_schema = ''tcus'' AND table_name = ''t_snow''',
                  '1', 'view status: premade is NULL for a custom encoder');

-- _decode_bounds decodes through the function
SET @tcus_id = (SELECT id FROM partman.part_config WHERE table_schema = 'tcus' AND table_name = 't_snow');
CALL partman._decode_bounds(@tcus_id, 1);
CALL tap.query_is('SELECT upper_t FROM partman._partition_decoded WHERE pos = 1',
                  '2026-11-11 00:00:00', '_decode_bounds: first instant');
CALL tap.query_is('SELECT COUNT(*) FROM partman._partition_decoded WHERE name = ''pmax'' AND upper_t IS NULL',
                  '1', '_decode_bounds: pmax has a NULL instant');
SET @tcus_id = (SELECT id FROM partman.part_config WHERE table_schema = 'tcus' AND table_name = 't_b36');
CALL partman._decode_bounds(@tcus_id, 1);
CALL tap.query_is('SELECT upper_t FROM partman._partition_decoded WHERE pos = 1',
                  '2026-11-11 00:00:00', '_decode_bounds: first instant of a text table');
CALL tap.partition_rows_is('tcus', 't_b36', 'p20261111', 1, 'base 36 text: the row sits in its partition');

-- the pure functions cannot call a user function
CALL tap.throws_ok('SELECT partman._time_to_bound(NOW(), ''range_columns_custom'', ''none'', ''bigint'')',
                   'come from _encode_time_by', '_time_to_bound refuses the custom method');
CALL tap.ok(partman._bound_to_time('5', 'range_columns_custom', 'none', NULL) IS NULL, '_bound_to_time gives NULL for the custom method');

-- the stage drain of pmax is not available with an encoder
CALL tap.throws_ok('CALL partman.partition_data_proc(''tcus.t_snow'', NULL, ''{"method": "stage"}'')',
                   'is not supported with time_encoder and time_decoder', 'partition_data_proc method stage is refused');

-- show_partition_name goes through the decoder and the encoder
CALL partman.show_partition_name('tcus.t_snow', '2026-11-11 09:00:00');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_name, lower_bound, upper_bound, partition_exists) FROM partman.partman_result',
                  'p20261111|2026-11-11 00:00:00|2026-11-12 00:00:00|1', 'show_partition_name: an existing partition');
CALL partman.show_partition_name('tcus.t_snow', '2026-11-30 10:00:00');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_name, lower_bound, upper_bound, partition_exists) FROM partman.partman_result',
                  'p20261130|2026-11-30 00:00:00|2026-12-01 00:00:00|0', 'show_partition_name: a partition that does not exist yet');

-- check_default counts rows in pmax of a custom table
INSERT INTO tcus.t_snow (ts) VALUES (tcus.snow_enc('2030-01-01 00:00:00'));
CALL partman.check_default(1);
CALL tap.query_is('SELECT row_count FROM partman.partman_result WHERE table_schema = ''tcus'' AND table_name = ''t_snow''',
                  '1', 'check_default: a row in pmax of a custom table');

-- cleanup (DROP DATABASE also drops every function above)
DELETE FROM partman.part_config WHERE table_schema = 'tcus';
DROP DATABASE tcus;

CALL tap.finish();
