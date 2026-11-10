-- very large intervals: '100 years' (the grammar takes any positive count), names and bounds centuries ahead,
-- the grid anchored on the first partition, bounds up to year 9900, a refusal at the end of DATETIME
CALL tap.plan(36);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.century (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.century'', ''created_at'', ''time'', ''100 years'', 2)', 'create_parent with 100 years');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''century''', '100 year', 'stored as 100 year');
CALL tap.partitions_are('t', 'century', 'p2026,p2126,p2226,pmax', 'one partition per century, named by year');
CALL tap.partition_bound_is('t', 'century', 'p2026', '''2126-01-01 00:00:00''', 'first bound');
CALL tap.partition_bound_is('t', 'century', 'p2226', '''2326-01-01 00:00:00''', 'last bound');

INSERT INTO t.century (created_at) VALUES ('2125-12-31 23:59:59'), ('2126-01-01 00:00:00'), ('2300-06-01 00:00:00');
CALL tap.partition_rows_is('t', 'century', 'p2026', 1, 'last second of the first century');
CALL tap.partition_rows_is('t', 'century', 'p2126', 1, 'first second of the second');
CALL tap.partition_rows_is('t', 'century', 'p2226', 1, 'year 2300');
CALL tap.partition_rows_is('t', 'century', 'pmax', 0, 'pmax empty');

-- still 2026: the target is 2026 + 3 centuries, nothing to add
CALL tap.set_now('2026-12-31 23:59:59');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'century', 'p2026,p2126,p2226,pmax', 'same year: nothing added');
-- New Year: premake counts from the calendar year (as for any n-year, n-month interval), one more
CALL tap.set_now('2027-01-01 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'century', 'p2026,p2126,p2226,p2326,pmax', 'New Year: one more');
CALL tap.partition_bound_is('t', 'century', 'p2326', '''2426-01-01 00:00:00''', 'bound a century further');

-- retention of 100 years: nothing is that old
UPDATE partman.part_config SET retention = '100 years', retention_keep_table = 0 WHERE table_name = 'century';
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'century', 'p2026,p2126,p2226,p2326,pmax', 'retention 100 years drops nothing');
CALL tap.query_is('SELECT COUNT(*) FROM t.century', '3', 'rows kept');
CALL tap.log_count_is('t.century', NULL, 'error', 0, 'no error logged');

-- the grammar
CREATE TABLE t.bad (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''0 year'', 1)',
                   '^partman: invalid time interval: 0 year$', 'zero years');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''100 centuries'', 1)',
                   '^partman: invalid time interval: 100 centuries$', 'no century unit');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''bad''', '0', 'no config left behind');

-- far ahead: first partition in 2900 (start_partition goes up to 2999-12-31)
CREATE TABLE t.far (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_partition(''t.far'', ''created_at'', ''100 year'', ''{"premake": 2, "start_partition": "2900-01-01"}'')',
                  'create_partition from the year 2900');
CALL tap.partitions_are('t', 'far', 'p2900,p3000,p3100,pmax', 'names past the year 3000');
CALL tap.partition_bound_is('t', 'far', 'p2900', '''3000-01-01 00:00:00''', 'first bound');
CALL tap.partition_bound_is('t', 'far', 'p3100', '''3200-01-01 00:00:00''', 'last bound');

CALL tap.lives_ok('CALL partman.create_partition_time(''t.far'', ''3350-01-01 00:00:00'')', 'create_partition_time to 3350');
CALL tap.partitions_are('t', 'far', 'p2900,p3000,p3100,p3200,p3300,pmax', 'two more');
CALL tap.partition_bound_is('t', 'far', 'p3300', '''3400-01-01 00:00:00''', 'bound 3400');
CALL tap.lives_ok('CALL partman.create_partition_time(''t.far'', ''3399-12-31 23:59:59'')', 'a date already covered');
CALL tap.partition_count_is('t', 'far', 6, 'does nothing');

-- 65 partitions in one call, up to the century that holds 9899-12-31
CALL tap.lives_ok('CALL partman.create_partition_time(''t.far'', ''9899-12-31 23:59:59'')', 'create_partition_time to 9899');
CALL tap.partition_count_is('t', 'far', 71, '5 + 65 + pmax');
CALL tap.has_partition('t', 'far', 'p3400', 'first of the new ones');
CALL tap.partition_bound_is('t', 'far', 'p9800', '''9900-01-01 00:00:00''', 'last bound, year 9900');
INSERT INTO t.far (created_at) VALUES ('9899-12-31 23:59:59');
CALL tap.partition_rows_is('t', 'far', 'p9800', 1, 'last second before 9900');

-- the next bound would be year 10000, past DATETIME: refused, nothing created
CALL tap.throws_ok('CALL partman.create_partition_time(''t.far'', ''9999-12-31 23:59:59'')',
                   '^partman: partition boundary is past the supported DATETIME range; nothing created$', 'bound past the DATETIME range refused');
CALL tap.partition_count_is('t', 'far', 71, 'nothing was created');
CALL tap.partition_rows_is('t', 'far', 'p9800', 1, 'rows untouched');

-- cleanup
DELETE FROM partman.part_config WHERE table_schema = 't' AND table_name IN ('century', 'far');
DROP TABLE t.century, t.bad, t.far;
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t''', '0', 'schema t empty again');

CALL tap.finish();
