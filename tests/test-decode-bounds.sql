-- _decode_bounds: the session table partman._partition_decoded holds one row per partition (position, name, bound as
-- stored, upper bound as an instant). Checked on a DATETIME table, a text_format table and an epoch table: the
-- row count, pmax with a NULL instant, ascending instants, the first bound and the agreement with the view
-- partitions, which decodes with the same function (tables without a time_zone setting: the procedure decodes in the
-- session time zone the caller set, the view in the table's).
CALL tap.plan(21);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.dd (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.dx (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(19) NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE t.de (id BIGINT NOT NULL AUTO_INCREMENT, ts INT UNSIGNED NOT NULL, PRIMARY KEY (id, ts));
CALL partman.create_parent('t.dd', 'created_at', 'time', '1 day', 3);
CALL partman.create_partition('t.dx', 'ts', '1 day', '{"premake": 2, "text_format": "datetime"}');
CALL partman.create_partition('t.de', 'ts', '1 day', '{"epoch": "seconds", "premake": 3}');

-- daily DATETIME
SET @id = (SELECT id FROM partman.part_config WHERE table_schema = 't' AND table_name = 'dd');
CALL partman._decode_bounds(@id, 1);
CALL tap.query_is('SELECT COUNT(*) = (SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''dd'') FROM partman._partition_decoded',
                  '1', 'daily DATETIME: one row per partition');
CALL tap.query_is('SELECT COUNT(*) FROM partman._partition_decoded WHERE bound_desc = ''MAXVALUE'' AND upper_t IS NULL AND name = ''pmax''',
                  '1', 'daily DATETIME: pmax has a NULL instant');
CALL tap.query_is('SELECT COUNT(*) FROM (SELECT upper_t, LAG(upper_t) OVER (ORDER BY pos) AS prev FROM partman._partition_decoded) AS x WHERE prev IS NOT NULL AND upper_t <= prev',
                  '0', 'daily DATETIME: instants ascend');
CALL tap.query_is('SELECT CONCAT(bound_desc, '' / '', upper_t) FROM partman._partition_decoded WHERE pos = 1',
                  '''2026-11-11 00:00:00'' / 2026-11-11 00:00:00', 'daily DATETIME: first bound');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(DATE_FORMAT(upper_t, ''%Y-%m-%d %H:%i:%s'') ORDER BY pos) FROM partman._partition_decoded WHERE upper_t IS NOT NULL) <=> (SELECT GROUP_CONCAT(upper_bound ORDER BY `position`) FROM partman.partitions WHERE table_schema = ''t'' AND table_name = ''dd'' AND upper_bound IS NOT NULL)',
                  '1', 'daily DATETIME: same instants as the partitions view');

-- text_format
SET @id = (SELECT id FROM partman.part_config WHERE table_schema = 't' AND table_name = 'dx');
CALL partman._decode_bounds(@id, 1);
CALL tap.query_is('SELECT COUNT(*) = (SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''dx'') FROM partman._partition_decoded',
                  '1', 'text_format: one row per partition');
CALL tap.query_is('SELECT COUNT(*) FROM partman._partition_decoded WHERE bound_desc = ''MAXVALUE'' AND upper_t IS NULL AND name = ''pmax''',
                  '1', 'text_format: pmax has a NULL instant');
CALL tap.query_is('SELECT COUNT(*) FROM (SELECT upper_t, LAG(upper_t) OVER (ORDER BY pos) AS prev FROM partman._partition_decoded) AS x WHERE prev IS NOT NULL AND upper_t <= prev',
                  '0', 'text_format: instants ascend');
CALL tap.query_is('SELECT CONCAT(bound_desc, '' / '', upper_t) FROM partman._partition_decoded WHERE pos = 1',
                  '''2026-11-11 00:00:00'' / 2026-11-11 00:00:00', 'text_format: first bound');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(DATE_FORMAT(upper_t, ''%Y-%m-%d %H:%i:%s'') ORDER BY pos) FROM partman._partition_decoded WHERE upper_t IS NOT NULL) <=> (SELECT GROUP_CONCAT(upper_bound ORDER BY `position`) FROM partman.partitions WHERE table_schema = ''t'' AND table_name = ''dx'' AND upper_bound IS NOT NULL)',
                  '1', 'text_format: same instants as the partitions view');

-- epoch seconds
SET @id = (SELECT id FROM partman.part_config WHERE table_schema = 't' AND table_name = 'de');
CALL partman._decode_bounds(@id, 1);
CALL tap.query_is('SELECT COUNT(*) = (SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''de'') FROM partman._partition_decoded',
                  '1', 'epoch seconds: one row per partition');
CALL tap.query_is('SELECT COUNT(*) FROM partman._partition_decoded WHERE bound_desc = ''MAXVALUE'' AND upper_t IS NULL AND name = ''pmax''',
                  '1', 'epoch seconds: pmax has a NULL instant');
CALL tap.query_is('SELECT COUNT(*) FROM (SELECT upper_t, LAG(upper_t) OVER (ORDER BY pos) AS prev FROM partman._partition_decoded) AS x WHERE prev IS NOT NULL AND upper_t <= prev',
                  '0', 'epoch seconds: instants ascend');
CALL tap.query_is('SELECT CONCAT(bound_desc, '' / '', upper_t) FROM partman._partition_decoded WHERE pos = 1',
                  '1794355200 / 2026-11-11 00:00:00', 'epoch seconds: first bound');
CALL tap.query_is('SELECT (SELECT GROUP_CONCAT(DATE_FORMAT(upper_t, ''%Y-%m-%d %H:%i:%s'') ORDER BY pos) FROM partman._partition_decoded WHERE upper_t IS NOT NULL) <=> (SELECT GROUP_CONCAT(upper_bound ORDER BY `position`) FROM partman.partitions WHERE table_schema = ''t'' AND table_name = ''de'' AND upper_bound IS NOT NULL)',
                  '1', 'epoch seconds: same instants as the partitions view');

-- p_stats = 1 fills the statistics columns (0 for empty partitions), p_stats = 0 leaves them NULL; bounds are the same
SELECT GROUP_CONCAT(CONCAT(pos, name, bound_desc, COALESCE(upper_t, '')) ORDER BY pos) INTO @with_stats FROM partman._partition_decoded;
CALL tap.query_is('SELECT COUNT(*) FROM partman._partition_decoded WHERE table_rows IS NULL OR data_bytes IS NULL OR index_bytes IS NULL',
                  '0', 'p_stats = 1: statistics are filled');
CALL partman._decode_bounds(@id, 0);
SELECT GROUP_CONCAT(CONCAT(pos, name, bound_desc, COALESCE(upper_t, '')) ORDER BY pos) INTO @no_stats FROM partman._partition_decoded;
CALL tap.query_is('SELECT COUNT(*) FROM partman._partition_decoded WHERE table_rows IS NOT NULL OR data_bytes IS NOT NULL OR index_bytes IS NOT NULL',
                  '0', 'p_stats = 0: statistics are NULL');
CALL tap.query_is('SELECT @no_stats = @with_stats', '1', 'p_stats = 0: bounds unchanged');

-- _bounds(id, 0) leaves the statistics NULL; position, name and bounds equal those of _bounds(id, 1)
CALL partman._bounds(@id, 1);
SELECT GROUP_CONCAT(CONCAT(pos, name, is_pmax, COALESCE(lower_text, ''), COALESCE(upper_text, '')) ORDER BY pos) INTO @b_with FROM partman._partition_bounds;
CALL partman._bounds(@id, 0);
SELECT GROUP_CONCAT(CONCAT(pos, name, is_pmax, COALESCE(lower_text, ''), COALESCE(upper_text, '')) ORDER BY pos) INTO @b_without FROM partman._partition_bounds;
CALL tap.query_is('SELECT COUNT(*) FROM partman._partition_bounds WHERE table_rows IS NOT NULL OR data_bytes IS NOT NULL OR index_bytes IS NOT NULL',
                  '0', '_bounds(id, 0): statistics are NULL');
CALL tap.query_is('SELECT @b_with = @b_without', '1', '_bounds(id, 0): position, name and bounds equal _bounds(id, 1)');

CALL tap.throws_ok('CALL partman._decode_bounds(0, 1)', '^partman: not managed: configuration id 0', 'unmanaged id refused');

CALL tap.finish();
