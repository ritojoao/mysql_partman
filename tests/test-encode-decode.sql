-- _encode_time and _decode_value: the procedures that need them use to turn an instant into bound text and a row value
-- into an instant. For now they wrap _time_to_bound and _value_to_time, so each result must equal the function's.
-- Checked on a DATETIME table, an epoch seconds table and a text_format table, with a round trip and an unknown id.
CALL tap.plan(15);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.ed (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.ee (id BIGINT NOT NULL AUTO_INCREMENT, ts INT UNSIGNED NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE t.ex (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(19) NOT NULL, PRIMARY KEY (id, ts));
CALL partman.create_parent('t.ed', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition('t.ee', 'ts', '1 day', '{"epoch": "seconds", "premake": 3}');
CALL partman.create_partition('t.ex', 'ts', '1 day', '{"premake": 2, "text_format": "datetime"}');
SET @t = '2026-11-11 00:00:00';

-- daily DATETIME
SET @id = (SELECT id FROM partman.part_config WHERE table_schema = 't' AND table_name = 'ed');
CALL partman._encode_time(@id, @t, @txt);
CALL tap.is(@txt, '''2026-11-11 00:00:00''', 'DATETIME: _encode_time gives the quoted literal');
CALL tap.is(@txt, partman._time_to_bound(@t, 'range_columns', 'none', 'datetime'), 'DATETIME: _encode_time equals _time_to_bound');
CALL partman._decode_value(@id, '2026-11-11 00:00:00', @d);
CALL tap.is(@d, partman._value_to_time('2026-11-11 00:00:00', 'range_columns', 'none'), 'DATETIME: _decode_value equals _value_to_time');
CALL tap.is(@d, @t, 'DATETIME: _decode_value gives the instant');
CALL tap.is(partman._bound_to_time(@txt, 'range_columns', 'none', NULL), @t, 'DATETIME: bound text decodes back to the instant');

-- epoch seconds
SET @id = (SELECT id FROM partman.part_config WHERE table_schema = 't' AND table_name = 'ee');
CALL partman._encode_time(@id, @t, @txt);
CALL tap.is(@txt, '1794355200', 'epoch seconds: _encode_time gives the integer');
CALL tap.is(@txt, partman._time_to_bound(@t, 'range_int_epoch', 'seconds', 'int'), 'epoch seconds: _encode_time equals _time_to_bound');
CALL partman._decode_value(@id, '1794355200', @d);
CALL tap.is(@d, partman._value_to_time('1794355200', 'range_int_epoch', 'seconds'), 'epoch seconds: _decode_value equals _value_to_time');
CALL tap.is(@d, @t, 'epoch seconds: round trip through the two procedures');

-- text_format
SET @id = (SELECT id FROM partman.part_config WHERE table_schema = 't' AND table_name = 'ex');
CALL partman._encode_time(@id, @t, @txt);
CALL tap.is(@txt, '''2026-11-11 00:00:00''', 'text_format: _encode_time gives the quoted text');
CALL tap.is(@txt, (SELECT partman._time_to_bound(@t, partition_method, epoch, 'varchar') FROM partman.part_config WHERE id = @id), 'text_format: _encode_time equals _time_to_bound');
CALL partman._decode_value(@id, '2026-11-11 00:00:00', @d);
CALL tap.is(@d, (SELECT partman._value_to_time('2026-11-11 00:00:00', partition_method, epoch) FROM partman.part_config WHERE id = @id), 'text_format: _decode_value equals _value_to_time');
CALL tap.is(@d, @t, 'text_format: round trip through the two procedures');

CALL tap.throws_ok('CALL partman._encode_time(0, NOW(), @x)', '^partman: not managed: configuration id 0', '_encode_time: unmanaged id refused');
CALL tap.throws_ok('CALL partman._decode_value(0, ''2026-11-11'', @x)', '^partman: not managed: configuration id 0', '_decode_value: unmanaged id refused');

CALL tap.finish();
