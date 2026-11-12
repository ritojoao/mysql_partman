-- option time_encoder: an encoder that is valid at create time but returns NULL for a later instant. The guard
-- 'time encoder returned NULL for a partition bound' must stop run_maintenance_table (the error goes to part_log),
-- create_partition_time and partition_gap_fill (both raise it), and leave the partitions and the rows as they were.
-- The encoder returns NULL after the instant in the user variable @tcnb_cut (NULL = never), so the table is built
-- first and the cutoff is set afterwards.
CALL tap.plan(8);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
SET @tcnb_cut = NULL;
DROP DATABASE IF EXISTS tcnb;
CREATE DATABASE tcnb;

CREATE FUNCTION tcnb.enc(p_t DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL
  RETURN IF(p_t > @tcnb_cut, NULL, TIMESTAMPDIFF(SECOND, '2020-01-01 00:00:00', p_t) * 4194304);
CREATE FUNCTION tcnb.dec(p_v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN TIMESTAMPADD(SECOND, p_v DIV 4194304, '2020-01-01 00:00:00');

CREATE TABLE tcnb.m  (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CREATE TABLE tcnb.cr (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CALL partman.create_partition('tcnb.m', 'ts', '1 day', '{"premake": 2, "time_encoder": "tcnb.enc", "time_decoder": "tcnb.dec"}');
CALL partman.create_partition('tcnb.cr', 'ts', '1 day', '{"premake": 2, "time_encoder": "tcnb.enc", "time_decoder": "tcnb.dec"}');

-- a partition that spans four days: pold [NULL, 11-01)  pwide [11-01, 11-05)  pmax. One day is 86400 * 4194304.
SET @tcnb_b1 = tcnb.enc('2026-11-01 00:00:00'), @tcnb_b5 = tcnb.enc('2026-11-05 00:00:00');
SET @tcnb_q = CONCAT('CREATE TABLE tcnb.g (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts)) ',
                     'PARTITION BY RANGE COLUMNS (ts) (PARTITION pold VALUES LESS THAN (', @tcnb_b1, '), ',
                     'PARTITION pwide VALUES LESS THAN (', @tcnb_b5, '), PARTITION pmax VALUES LESS THAN (MAXVALUE))');
PREPARE tcnb_s FROM @tcnb_q;
EXECUTE tcnb_s;
DEALLOCATE PREPARE tcnb_s;
CALL partman.create_partition('tcnb.g', 'ts', '1 day', '{"premake": 1, "time_encoder": "tcnb.enc", "time_decoder": "tcnb.dec"}');
INSERT INTO tcnb.g (ts) VALUES (tcnb.enc('2026-11-02 00:00:00')), (tcnb.enc('2026-11-03 00:00:00')), (tcnb.enc('2026-11-04 23:00:00'));

SET @tcnb_m_parts  = (SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 'tcnb' AND TABLE_NAME = 'm');
SET @tcnb_cr_parts = (SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 'tcnb' AND TABLE_NAME = 'cr');
SET @tcnb_g_parts  = (SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 'tcnb' AND TABLE_NAME = 'g');

-- maintenance: the instants after 11-13 have no bound; the error is logged, nothing is added
SET @tcnb_cut = '2026-11-13 00:00:00';
CALL tap.set_now('2026-11-20 12:00:00');
CALL partman.run_maintenance_table('tcnb.m', NULL, FALSE);
CALL tap.log_count_is('tcnb.m', 'maintenance', 'error', 1, 'maintenance: the failure is logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_schema = ''tcnb'' AND table_name = ''m'' AND status = ''error'' AND message LIKE ''%time_encoder returned NULL%''',
                  '1', 'maintenance: the logged message is the NULL encoder error');
CALL tap.query_is('SELECT COUNT(*) = @tcnb_m_parts FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tcnb'' AND TABLE_NAME = ''m''',
                  '1', 'maintenance: no partition added');

-- create_partition_time
CALL tap.throws_ok('CALL partman.create_partition_time(''tcnb.cr'', ''2026-12-01 00:00:00'')',
                   '^partman: time_encoder returned NULL', 'create_partition_time raises the NULL encoder error');
CALL tap.query_is('SELECT COUNT(*) = @tcnb_cr_parts FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tcnb'' AND TABLE_NAME = ''cr''',
                  '1', 'create_partition_time: no partition added');

-- partition_gap_fill: the piece that ends at 11-05 has no bound
SET @tcnb_cut = '2026-11-03 00:00:00';
CALL tap.throws_ok('CALL partman.partition_gap_fill(''tcnb.g'', 0)',
                   '^partman: time_encoder returned NULL', 'partition_gap_fill raises the NULL encoder error');
CALL tap.query_is('SELECT COUNT(*) = @tcnb_g_parts FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tcnb'' AND TABLE_NAME = ''g''',
                  '1', 'partition_gap_fill: the wide partition was not split');
CALL tap.partition_rows_is('tcnb', 'g', 'pwide', 3, 'partition_gap_fill: the rows stay in the wide partition');

-- cleanup (DROP DATABASE also drops both functions)
SET @tcnb_cut = NULL;
DELETE FROM partman.part_config WHERE table_schema = 'tcnb';
DROP DATABASE tcnb;

CALL tap.finish();
