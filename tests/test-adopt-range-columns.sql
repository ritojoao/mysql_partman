-- adopt an existing monthly DATE layout
CALL tap.plan(4);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.sales (sold_on DATE NOT NULL, amount INT)
  PARTITION BY RANGE COLUMNS (sold_on) (
    PARTITION p202610 VALUES LESS THAN ('2026-11-01'),
    PARTITION p202611 VALUES LESS THAN ('2026-12-01'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.sales VALUES ('2026-10-15', 1), ('2026-11-09', 2);

CALL tap.lives_ok('CALL partman.create_parent(''t.sales'', ''sold_on'', ''time'', ''monthly'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'sales', 'p202610,p202611,p202612,p202701,pmax', 'premade months');
CALL tap.partition_bound_is('t', 'sales', 'p202701', '''2027-02-01''', 'DATE bound');
CALL tap.query_is('SELECT COUNT(*) FROM t.sales', '2', 'rows untouched');

CALL tap.finish();
