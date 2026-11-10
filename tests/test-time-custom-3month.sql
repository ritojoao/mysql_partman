-- time, '2 month' (quarterly has its own file): partitions on odd months, quarterly alias, retention
CALL tap.plan(15);
CALL tap.set_now('2026-11-15 08:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.events'', ''created_at'', ''time'', ''2 month'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'events', 'p202611,p202701,p202703,pmax', 'two-month steps from the first of the month');
CALL tap.partition_bound_is('t', 'events', 'p202611', '''2027-01-01 00:00:00''', 'first bound');
CALL tap.partition_bound_is('t', 'events', 'p202703', '''2027-05-01 00:00:00''', 'last bound');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''events''', '2 month', 'stored form');

INSERT INTO t.events (created_at) VALUES ('2026-11-01 00:00:00'), ('2026-12-31 23:59:59'), ('2027-01-01 00:00:00');
CALL tap.partition_rows_is('t', 'events', 'p202611', 2, 'November and December');
CALL tap.partition_rows_is('t', 'events', 'p202701', 1, 'first second of January');
CALL tap.partition_rows_is('t', 'events', 'pmax', 0, 'pmax empty');

CALL tap.set_now('2026-12-01 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p202611,p202701,p202703,p202705,pmax', 'December: one added');
CALL tap.partition_bound_is('t', 'events', 'p202705', '''2027-07-01 00:00:00''', 'new bound');

UPDATE partman.part_config SET retention = '6 month', retention_keep_table = 0 WHERE table_name = 'events';
CALL tap.set_now('2027-07-01 00:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'events', 'p202701,p202703,p202705,p202707,p202709,p202711,pmax', 'cut 2027-01-01 equals the bound: first dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '1', 'its rows are gone');

-- quarterly alias is '3 month'
CREATE TABLE t.q (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL tap.set_now('2026-11-15 08:00:00');
CALL tap.lives_ok('CALL partman.create_parent(''t.q'', ''created_at'', ''time'', ''Quarterly'', 1)', 'create_parent quarterly');
CALL tap.query_is('SELECT partition_interval FROM partman.part_config WHERE table_name = ''q''', '3 month', 'alias stored as 3 month');
CALL tap.partitions_are('t', 'q', 'p202611,p202702,pmax', 'three-month step');
CALL tap.finish();
