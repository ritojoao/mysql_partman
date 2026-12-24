-- A TIMESTAMP bound past the range of UNIX_TIMESTAMP (NULL on MariaDB: 2038 before 11.5) is refused; the partition
-- is not left out in silence.
CALL tap.plan(3);
SET time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- MariaDB stops at 2106 at the latest, so 2200 is out of its range on every version
CALL tap.query_is('SELECT partman._time_to_bound(NULL, ''range_unix_timestamp'', ''none'', ''timestamp'') IS NULL',
                  '1', 'NULL stays NULL');
SET @sql = IF(tap.is_mariadb(),
  'CALL tap.throws_ok(''SELECT partman._time_to_bound(''''2200-01-01'''', ''''range_unix_timestamp'''', ''''none'''', ''''timestamp'''') INTO @b'', ''outside the range of UNIX_TIMESTAMP'', ''a bound that UNIX_TIMESTAMP cannot give is refused'')',
  'CALL tap.ok(partman._time_to_bound(''2200-01-01'', ''range_unix_timestamp'', ''none'', ''timestamp'') > 0, ''MySQL encodes the year 2200'')');
PREPARE s FROM @sql;
EXECUTE s;
DEALLOCATE PREPARE s;

CREATE TABLE t.ts (id BIGINT NOT NULL, ts TIMESTAMP NOT NULL, PRIMARY KEY (id, ts));
SET @sql = IF(UNIX_TIMESTAMP('2040-01-01') IS NULL,
  'CALL tap.throws_ok(''CALL partman.create_partition(''''t.ts'''', ''''ts'''', ''''1 year'''', ''''{"premake": 15}'''')'', ''boundary is outside the range of UNIX_TIMESTAMP'', ''premake past 2038 is refused'')',
  'CALL tap.lives_ok(''CALL partman.create_partition(''''t.ts'''', ''''ts'''', ''''1 year'''', ''''{"premake": 15}'''')'', ''premake past 2038 works on this server'')');
PREPARE s FROM @sql;
EXECUTE s;
DEALLOCATE PREPARE s;

CALL tap.finish();
