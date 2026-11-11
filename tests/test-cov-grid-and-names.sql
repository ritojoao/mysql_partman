-- grid and naming functions: _time_floor, _time_name, _time_literal
CALL tap.plan(20);

-- _time_floor: p_n only matters for second, minute and hour
CALL tap.`is`(partman._time_floor('2026-11-10 12:34:56', 30, 'SECOND'), '2026-11-10 12:34:30', 'floor: 30 seconds');
CALL tap.`is`(partman._time_floor('2026-11-10 13:00:00', 45, 'MINUTE'), '2026-11-10 12:45:00', 'floor: 45 minutes count from midnight');
CALL tap.`is`(partman._time_floor('2026-11-10 23:59:59', 8, 'HOUR'), '2026-11-10 16:00:00', 'floor: 8 hours: last slot of the day starts at 16:00');
CALL tap.`is`(partman._time_floor('2026-11-10 12:59:59', 1, 'HOUR'), '2026-11-10 12:00:00', 'floor: 1 hour drops minutes and seconds');
CALL tap.`is`(partman._time_floor('2026-11-10 12:00:00', 3, 'DAY'), '2026-11-10 00:00:00', 'floor: day ignores n');
CALL tap.`is`(partman._time_floor('2026-11-12 12:00:00', 4, 'WEEK'), '2026-11-09 00:00:00', 'floor: week ignores n and starts on Monday');
CALL tap.`is`(partman._time_floor('2026-11-10 12:00:00', 3, 'MONTH'), '2026-11-01 00:00:00', 'floor: month ignores n');
CALL tap.`is`(partman._time_floor('2026-11-10 12:00:00', 5, 'YEAR'), '2026-01-01 00:00:00', 'floor: year ignores n');

-- _time_name: default pattern per unit, custom pattern
CALL tap.`is`(partman._time_name('2026-11-10 13:05:09', 'SECOND', NULL), 'p20261110_130509', 'name: second');
CALL tap.`is`(partman._time_name('2026-11-10 13:05:00', 'MINUTE', NULL), 'p20261110_130500', 'name: minute');
CALL tap.`is`(partman._time_name('2026-11-10 13:00:00', 'HOUR', NULL), 'p20261110_130000', 'name: hour');
CALL tap.`is`(partman._time_name('2026-11-10 00:00:00', 'DAY', NULL), 'p20261110', 'name: day');
CALL tap.`is`(partman._time_name('2026-11-09 00:00:00', 'WEEK', NULL), 'p20261109', 'name: week uses the day pattern');
CALL tap.`is`(partman._time_name('2026-11-01 00:00:00', 'MONTH', NULL), 'p202611', 'name: month');
CALL tap.`is`(partman._time_name('2026-01-01 00:00:00', 'YEAR', NULL), 'p2026', 'name: year');
CALL tap.`is`(partman._time_name('2026-11-10 00:00:00', 'DAY', '%Y_%m_%d'), 'p2026_11_10', 'name: custom pattern');
CALL tap.`is`(partman._time_name('2026-11-01 00:00:00', 'MONTH', '%y%m'), 'p2611', 'name: custom pattern replaces the unit default');

-- _time_literal
CALL tap.`is`(partman._time_literal('2026-11-10 12:34:56', 'datetime'), '''2026-11-10 12:34:56''', 'literal: datetime is quoted with the time');
CALL tap.`is`(partman._time_literal('2026-11-10 12:34:56', 'date'), '''2026-11-10''', 'literal: date drops the time');
CALL tap.`is`(partman._time_literal('2026-11-10 12:34:56', 'timestamp'), '''2026-11-10 12:34:56''', 'literal: timestamp keeps the time');
CALL tap.finish();
