-- plain helpers: _qi, _text_format, _epoch_factor, _part_place, _setting, _parse_interval
CALL tap.plan(40);

-- _qi
CALL tap.`is`(partman._qi('events'), '`events`', 'qi: plain name');
CALL tap.`is`(partman._qi('a`b'), '`a``b`', 'qi: backtick doubled');
CALL tap.`is`(partman._qi('a``b'), '`a````b`', 'qi: two backticks become four');
CALL tap.`is`(partman._qi('my table'), '`my table`', 'qi: space kept');
CALL tap.`is`(partman._qi(''), '``', 'qi: empty name');

-- _text_format
CALL tap.`is`(partman._text_format('text_datetime'), '%Y-%m-%d %H:%i:%s', 'text_format: text_datetime');
CALL tap.`is`(partman._text_format('text_date'), '%Y-%m-%d', 'text_format: text_date');
CALL tap.`is`(partman._text_format('text_compact'), '%Y%m%d%H%i%s', 'text_format: text_compact');
CALL tap.`is`(partman._text_format('text_iso8601'), '%Y-%m-%dT%H:%i:%s', 'text_format: text_iso8601');
CALL tap.`is`(partman._text_format('text_yyyymmdd'), '%Y%m%d', 'text_format: text_yyyymmdd');
CALL tap.ok((partman._text_format('text_other')) IS NULL, 'text_format: unknown key gives NULL');
CALL tap.ok((partman._text_format(NULL)) IS NULL, 'text_format: NULL gives NULL');

-- _epoch_factor
CALL tap.`is`(partman._epoch_factor('seconds'), '1', 'epoch_factor: seconds');
CALL tap.`is`(partman._epoch_factor('milliseconds'), '1000', 'epoch_factor: milliseconds');
CALL tap.`is`(partman._epoch_factor('microseconds'), '1000000', 'epoch_factor: microseconds');
CALL tap.`is`(partman._epoch_factor('nanoseconds'), '1000000000', 'epoch_factor: nanoseconds');
CALL tap.ok((partman._epoch_factor('none')) IS NULL, 'epoch_factor: none gives NULL');
CALL tap.ok((partman._epoch_factor(NULL)) IS NULL, 'epoch_factor: NULL gives NULL');

-- _part_place
CALL tap.`is`(partman._part_place('p1', 0, NULL), '', 'part_place: no directory gives the empty string');
CALL tap.`is`(partman._part_place('p1', 3, NULL), '', 'part_place: subpartitions without a directory give the empty string');
CALL tap.`is`(partman._part_place('p1', NULL, '/data/x'), ' DATA DIRECTORY = ''/data/x''', 'part_place: directory only');
CALL tap.`is`(partman._part_place('p1', 0, '/data/x'), ' DATA DIRECTORY = ''/data/x''', 'part_place: 0 subpartitions is the same');
CALL tap.`is`(partman._part_place('p1', 1, '/d'), ' (SUBPARTITION `p1sp0` DATA DIRECTORY = ''/d'')', 'part_place: one subpartition');
CALL tap.`is`(partman._part_place('p1', 2, '/d'), ' (SUBPARTITION `p1sp0` DATA DIRECTORY = ''/d'', SUBPARTITION `p1sp1` DATA DIRECTORY = ''/d'')', 'part_place: two subpartitions named like the server does');

-- _setting
CALL tap.`is`(partman._setting('default_premake'), '4', 'setting: seeded default_premake');
CALL tap.`is`(partman._setting('analyze'), 'off', 'setting: seeded analyze');
CALL tap.ok((partman._setting('no_such_setting')) IS NULL, 'setting: missing row gives NULL');
INSERT INTO partman.part_settings (name, value) VALUES ('cov_probe', 'yes');
CALL tap.`is`(partman._setting('cov_probe'), 'yes', 'setting: a new row is read');
DELETE FROM partman.part_settings WHERE name = 'cov_probe';
CALL tap.ok((partman._setting('cov_probe')) IS NULL, 'setting: gone after delete');

-- _parse_interval
CALL partman._parse_interval('time', '3 Months', @n, @u);
CALL tap.`is`(CONCAT(@n, ' ', @u), '3 MONTH', 'parse: plural and mixed case');
CALL partman._parse_interval('time', '  2  hours ', @n, @u);
CALL tap.`is`(CONCAT(@n, ' ', @u), '2 HOUR', 'parse: padding and repeated spaces');
CALL partman._parse_interval('time', 'quarterly', @n, @u);
CALL tap.`is`(CONCAT(@n, ' ', @u), '3 MONTH', 'parse: quarterly is 3 month');
CALL partman._parse_interval('time', 'Weekly', @n, @u);
CALL tap.`is`(CONCAT(@n, ' ', @u), '1 WEEK', 'parse: alias is case folded');
CALL partman._parse_interval('time', '1 YEAR', @n, @u);
CALL tap.`is`(CONCAT(@n, ' ', @u), '1 YEAR', 'parse: upper case unit');
CALL partman._parse_interval('id', '100000', @n, @u);
CALL tap.`is`(CONCAT(@n, ' ', @u), '100000 ID', 'parse: id interval');
CALL partman._parse_interval('id', ' 25 ', @n, @u);
CALL tap.`is`(CONCAT(@n, ' ', @u), '25 ID', 'parse: id interval is trimmed');
CALL tap.throws_ok('CALL partman._parse_interval(''id'', ''1 day'', @n, @u)', '^partman: invalid id interval: 1 day$', 'parse: id type refuses a time text');
CALL tap.throws_ok('CALL partman._parse_interval(''id'', ''-5'', @n, @u)', '^partman: invalid id interval: -5$', 'parse: id type refuses a negative');
CALL tap.throws_ok('CALL partman._parse_interval(''time'', ''100000'', @n, @u)', '^partman: invalid time interval: 100000$', 'parse: time type refuses bare digits');
CALL tap.throws_ok('CALL partman._parse_interval(''time'', NULL, @n, @u)', '^partman: invalid time interval: NULL$', 'parse: NULL text');
CALL tap.finish();
