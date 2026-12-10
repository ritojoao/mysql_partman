-- adopting tables whose partition expression is stored with double quotes: MySQL keeps the identifier of a table
-- created with ANSI_QUOTES in sql_mode as "col" in PARTITION_EXPRESSION, whatever sql_mode the adopting session has
-- (MariaDB keeps backticks, so the first assertion is skipped there).
-- create_partition must still recognise RANGE COLUMNS(col) (it only stripped backticks). A RANGE (TO_DAYS(col)) table
-- keeps backticks in the stored expression; it is adopted here as a guard that stays green.
CALL tap.plan(11);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
SET @mode_before = @@SESSION.sql_mode;

SET SESSION sql_mode = CONCAT('ANSI_QUOTES,', @mode_before);
CREATE TABLE t.rc (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS (created_at) (
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CREATE TABLE t.td (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE (TO_DAYS(created_at)) (
    PARTITION p20261110 VALUES LESS THAN (TO_DAYS('2026-11-11')),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CREATE TABLE t.rc2 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))
  PARTITION BY RANGE COLUMNS (created_at) (
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
SET SESSION sql_mode = @mode_before;

CALL tap.skip_mariadb(1, 'MariaDB stores the expression with backticks');
CALL tap.query_is('SELECT LOCATE(''"'', PARTITION_EXPRESSION) > 0 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''rc'' AND PARTITION_NAME = ''pmax''',
                  '1', 'the stored expression of rc has double quotes');

-- adopted from a session without ANSI_QUOTES
CALL tap.lives_ok('CALL partman.create_partition(''t.rc'', ''created_at'', ''1 day'', ''{"premake": 2}'')', 'adopt RANGE COLUMNS created under ANSI_QUOTES');
CALL tap.query_is('SELECT partition_method FROM partman.part_config WHERE table_name = ''rc''', 'range_columns', 'rc: method range_columns');
CALL tap.partitions_are('t', 'rc', 'p20261110,p20261111,p20261112,pmax', 'rc: premake 2 ahead');
CALL tap.lives_ok('CALL partman.create_partition(''t.td'', ''created_at'', ''1 day'', ''{"premake": 2}'')', 'adopt TO_DAYS created under ANSI_QUOTES');
CALL tap.query_is('SELECT partition_method FROM partman.part_config WHERE table_name = ''td''', 'range_to_days', 'td: method range_to_days');
CALL tap.partitions_are('t', 'td', 'p20261110,p20261111,p20261112,pmax', 'td: premake 2 ahead');

-- adopted from a session with ANSI_QUOTES, then maintained
SET SESSION sql_mode = CONCAT('ANSI_QUOTES,', @mode_before);
CALL tap.lives_ok('CALL partman.create_partition(''t.rc2'', ''created_at'', ''1 day'', ''{"premake": 2}'')', 'adopt from an ANSI_QUOTES session');
CALL tap.set_now('2026-11-11 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance under ANSI_QUOTES');
SET SESSION sql_mode = @mode_before;
CALL tap.partitions_are('t', 'rc2', 'p20261110,p20261111,p20261112,p20261113,pmax', 'rc2: premake follows the clock');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '0', 'no error logged');

CALL tap.finish();
