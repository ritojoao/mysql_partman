-- Huge-table conversion: the new table's keys must include the partition column. create_partition on ev_new is
-- refused with the server's error 1503 behind the "partman: " prefix, whether the primary key or another unique key
-- lacks the column; the refusal leaves ev_new unpartitioned, unmanaged and empty; fixing the key lets the same call
-- succeed. The original table (with rows) is refused too, but for being non-empty: it cannot be partitioned in place.
-- Plan: 18 assertions.
CALL tap.plan(18);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, u INT NOT NULL, PRIMARY KEY (id), UNIQUE KEY uq_u (u));
INSERT INTO t.ev (created_at, u) VALUES ('2026-11-08 10:00:00', 1), ('2026-11-09 10:00:00', 2);

-- the original table as it is
CALL tap.throws_ok('CALL partman.create_partition(''t.ev'', ''created_at'', ''1 day'', ''{"premake": 2}'')',
                   '^partman: table is not empty', 'the original table: refused as non-empty before any key check');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '0',
                  'the refusal did not partition the original');

-- ev_new made with LIKE and no key change: primary key (id)
CREATE TABLE t.ev_new LIKE t.ev;
CALL tap.throws_ok('CALL partman.create_partition(''t.ev_new'', ''created_at'', ''1 day'', ''{"start_partition": "2026-11-08", "premake": 2}'')',
                   '^partman: A PRIMARY KEY must include all columns', 'ev_new with primary key (id): refused with a partman: prefix');
CALL tap.throws_ok('CALL partman.create_partition(''t.ev_new'', ''created_at'', ''1 day'', ''{"start_partition": "2026-11-08", "premake": 2}'')',
                   'must include all columns in the table''s partitioning function', 'the text is the one of the server (error 1503)');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new'' AND PARTITION_NAME IS NOT NULL', '0',
                  'ev_new has no partitions');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config', '0', 'nothing is managed');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev_new'' AND status = ''ok''', '0', 'no success is logged');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ev_new'', ''t.ev'', NULL)', '^partman: not managed: t.ev_new',
                   'the copy cannot start on an unmanaged table');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '0', 'ev_new stays empty');

-- the primary key fixed, the other unique key (u) still lacks created_at
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL tap.throws_ok('CALL partman.create_partition(''t.ev_new'', ''created_at'', ''1 day'', ''{"start_partition": "2026-11-08", "premake": 2}'')',
                   '^partman: A UNIQUE INDEX must include all columns in the table''s partitioning function', 'primary key fixed, unique key u lacks created_at: refused');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new'' AND PARTITION_NAME IS NOT NULL', '0',
                  'still no partitions');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config', '0', 'still nothing managed');

-- the same call after the fix
ALTER TABLE t.ev_new DROP INDEX uq_u, ADD UNIQUE KEY uq_u (u, created_at);
CALL tap.lives_ok('CALL partman.create_partition(''t.ev_new'', ''created_at'', ''1 day'', ''{"start_partition": "2026-11-08", "premake": 2}'')',
                  'all keys include created_at: the same call succeeds');
CALL tap.has_partition('t', 'ev_new', 'p20261108', 'partitioned from the start day');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''ev_new''', '1', 'managed');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.ev_new'', ''t.ev'', NULL)', 'the copy runs');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '2', 'both rows copied');
CALL tap.partition_rows_is('t', 'ev_new', 'pmax', 0, 'nothing in pmax');

CALL tap.finish();
