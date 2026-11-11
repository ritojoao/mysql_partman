-- calendar functions: _time_trunc, _time_steps, _time_add (edges of weeks, quarters, month ends, leap days, range)
CALL tap.plan(28);

-- _time_trunc
CALL tap.`is`(partman._time_trunc('2026-11-10 12:34:56', 'DAY'), '2026-11-10 00:00:00', 'trunc day');
CALL tap.`is`(partman._time_trunc('2026-11-10 12:34:56', 'WEEK'), '2026-11-09 00:00:00', 'trunc week: Tuesday goes back to Monday');
CALL tap.`is`(partman._time_trunc('2027-01-01 08:00:00', 'WEEK'), '2026-12-28 00:00:00', 'trunc week: Friday Jan 1 belongs to the week of Dec 28');
CALL tap.`is`(partman._time_trunc('2026-11-09 23:59:59', 'WEEK'), '2026-11-09 00:00:00', 'trunc week: Monday stays');
CALL tap.`is`(partman._time_trunc('2026-11-15 10:00:00', 'WEEK'), '2026-11-09 00:00:00', 'trunc week: Sunday goes back six days');
CALL tap.`is`(partman._time_trunc('2026-11-30 23:59:59', 'MONTH'), '2026-11-01 00:00:00', 'trunc month');
CALL tap.`is`(partman._time_trunc('2026-03-31 10:00:00', 'QUARTER'), '2026-01-01 00:00:00', 'trunc quarter 1 ends Mar 31');
CALL tap.`is`(partman._time_trunc('2026-04-01 00:00:00', 'QUARTER'), '2026-04-01 00:00:00', 'trunc quarter 2 starts Apr 1');
CALL tap.`is`(partman._time_trunc('2026-09-30 10:00:00', 'QUARTER'), '2026-07-01 00:00:00', 'trunc quarter 3');
CALL tap.`is`(partman._time_trunc('2026-12-31 23:59:59', 'QUARTER'), '2026-10-01 00:00:00', 'trunc quarter 4');
CALL tap.`is`(partman._time_trunc('2026-12-31 23:59:59', 'YEAR'), '2026-01-01 00:00:00', 'trunc year');
CALL tap.ok((partman._time_trunc('2026-11-10 12:00:00', 'HOUR')) IS NULL, 'trunc: a unit it does not know gives NULL');

-- _time_steps: whole intervals from p_last up to p_ts
CALL tap.`is`(partman._time_steps('2026-11-10 00:00:00', '2026-11-09 23:59:59', 1, 'DAY'), '-1', 'steps: before the start gives -1');
CALL tap.`is`(partman._time_steps('2026-11-10 00:00:00', '2026-11-10 00:00:00', 1, 'DAY'), '0', 'steps: same instant gives 0');
CALL tap.`is`(partman._time_steps('2026-11-10 00:00:00', '2026-11-13 12:00:00', 1, 'DAY'), '3', 'steps: days, partial day ignored');
CALL tap.`is`(partman._time_steps('2026-11-10 00:00:00', '2026-11-20 00:00:00', 3, 'DAY'), '3', 'steps: 3-day step: 10 days is 3 whole steps');
CALL tap.`is`(partman._time_steps('2026-01-31 00:00:00', '2026-02-28 00:00:00', 1, 'MONTH'), '1', 'steps: month step from Jan 31 reaches Feb 28');
CALL tap.`is`(partman._time_steps('2026-11-10 00:00:00', '2026-11-10 05:59:59', 2, 'HOUR'), '2', 'steps: 2-hour step: 5h59m59s is 2 whole steps');
CALL tap.`is`(partman._time_steps('2026-11-09 00:00:00', '2026-11-30 00:00:00', 1, 'WEEK'), '3', 'steps: weeks');
CALL tap.`is`(partman._time_steps('2024-02-29 00:00:00', '2025-02-28 23:59:59', 1, 'YEAR'), '1', 'steps: year step from Feb 29 reaches Feb 28');
CALL tap.`is`(partman._time_steps('2026-11-10 00:00:00', '2026-11-10 00:01:30', 30, 'SECOND'), '3', 'steps: 30-second step');

-- _time_add
CALL tap.`is`(partman._time_add('2026-01-31 00:00:00', 1, 'MONTH'), '2026-02-28 00:00:00', 'add: month end clamps to Feb 28');
CALL tap.`is`(partman._time_add('2028-01-31 00:00:00', 1, 'MONTH'), '2028-02-29 00:00:00', 'add: month end clamps to leap Feb 29');
CALL tap.`is`(partman._time_add('2024-02-29 00:00:00', 1, 'YEAR'), '2025-02-28 00:00:00', 'add: Feb 29 plus a year is Feb 28');
CALL tap.`is`(partman._time_add('2026-11-10 23:59:59', 1, 'SECOND'), '2026-11-11 00:00:00', 'add: second rolls over midnight');
CALL tap.`is`(partman._time_add('2026-12-28 00:00:00', 2, 'WEEK'), '2027-01-11 00:00:00', 'add: two weeks across New Year');
CALL tap.ok((partman._time_add('2026-11-10 00:00:00', 1, 'DECADE')) IS NULL, 'add: a unit it does not know gives NULL');
CALL tap.ok((partman._time_add('9999-12-31 00:00:00', 1, 'DAY')) IS NULL, 'add: past the DATETIME range gives NULL');
CALL tap.finish();
