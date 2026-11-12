-- time intervals: every alias, case and spacing variants, multi-unit steps, normalised stored form, rejected texts
CALL tap.plan(39);
CALL tap.set_now('2026-11-10 12:00:00');  -- a Tuesday; its Monday is 2026-11-09

CREATE TABLE t.hrly (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.hrly'', ''created_at'', ''time'', ''hourly'', 1)', 'create_parent hourly');
CALL tap.partitions_are('t', 'hrly', 'p20261110_120000,p20261110_130000,pmax', 'layout hourly');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''hrly''', '1 hour', 'stored form hourly');

CREATE TABLE t.dly (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.dly'', ''created_at'', ''time'', ''DAILY'', 1)', 'create_parent upper case DAILY');
CALL tap.partitions_are('t', 'dly', 'p20261110,p20261111,pmax', 'layout upper case DAILY');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''dly''', '1 day', 'stored form upper case DAILY');

CREATE TABLE t.wkly (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.wkly'', ''created_at'', ''time'', ''weekly'', 1)', 'create_parent weekly');
CALL tap.partitions_are('t', 'wkly', 'p20261109,p20261116,pmax', 'layout weekly');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''wkly''', '1 week', 'stored form weekly');

CREATE TABLE t.mthly (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.mthly'', ''created_at'', ''time'', ''monthly'', 1)', 'create_parent monthly');
CALL tap.partitions_are('t', 'mthly', 'p202611,p202612,pmax', 'layout monthly');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''mthly''', '1 month', 'stored form monthly');

CREATE TABLE t.yrly (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.yrly'', ''created_at'', ''time'', ''yearly'', 1)', 'create_parent yearly');
CALL tap.partitions_are('t', 'yrly', 'p2026,p2027,pmax', 'layout yearly');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''yrly''', '1 year', 'stored form yearly');

CREATE TABLE t.h2 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.h2'', ''created_at'', ''time'', ''  2   HOURS '', 1)', 'create_parent padded 2 HOURS');
CALL tap.partitions_are('t', 'h2', 'p20261110_120000,p20261110_140000,pmax', 'layout padded 2 HOURS');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''h2''', '2 hour', 'stored form padded 2 HOURS');
CALL tap.partition_bound_is('t', 'h2', 'p20261110_140000', '''2026-11-10 16:00:00''', 'last bound padded 2 HOURS');

CREATE TABLE t.d3 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.d3'', ''created_at'', ''time'', ''03 day'', 1)', 'create_parent 03 day');
CALL tap.partitions_are('t', 'd3', 'p20261110,p20261113,pmax', 'layout 03 day');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''d3''', '3 day', 'stored form 03 day');
CALL tap.partition_bound_is('t', 'd3', 'p20261113', '''2026-11-16 00:00:00''', 'last bound 03 day');

CREATE TABLE t.w3 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.w3'', ''created_at'', ''time'', ''3 weeks'', 1)', 'create_parent 3 weeks');
CALL tap.partitions_are('t', 'w3', 'p20261109,p20261130,pmax', 'layout 3 weeks');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''w3''', '3 week', 'stored form 3 weeks');
CALL tap.partition_bound_is('t', 'w3', 'p20261130', '''2026-12-21 00:00:00''', 'last bound 3 weeks');

CREATE TABLE t.bad (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''fortnightly'', 1)', '^partman: invalid time interval: fortnightly$', 'rejects [fortnightly]');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''1 fortnight'', 1)', '^partman: invalid time interval: 1 fortnight$', 'rejects [1 fortnight]');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''-1 day'', 1)', '^partman: invalid time interval: -1 day$', 'rejects [-1 day]');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''1.5 day'', 1)', '^partman: invalid time interval: 1.5 day$', 'rejects [1.5 day]');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', '''', 1)', '^partman: invalid time interval: $', 'rejects []');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''day'', 1)', '^partman: invalid time interval: day$', 'rejects [day]');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''1day'', 1)', '^partman: invalid time interval: 1day$', 'rejects [1day]');
CREATE TABLE t.ids (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_parent(''t.ids'', ''id'', ''id'', ''abc'', 1)', '^partman: invalid id interval: abc$', 'id interval must be digits');
CALL tap.throws_ok('CALL partman.create_parent(''t.ids'', ''id'', ''id'', ''0'', 1)', '^partman: invalid id interval: 0$', 'id interval zero');
CALL tap.throws_ok('CALL partman.create_parent(''t.bad'', ''created_at'', ''time'', ''99999999999999999999 day'', 1)', '^partman: invalid time interval: 99999999999999999999 day$', 'oversized time interval is a partman error, not errno 1264');
CALL tap.throws_ok('CALL partman.create_parent(''t.ids'', ''id'', ''id'', ''99999999999999999999'', 1)', '^partman: invalid id interval: 99999999999999999999$', 'oversized id interval is a partman error, not errno 1264');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''bad'', ''ids'')', '0', 'rejected calls leave no config row');
CALL tap.finish();
