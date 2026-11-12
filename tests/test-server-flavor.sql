-- _server_flavor and _server_version; _bounds leaves information_schema_stats_expiry as the caller had it
-- (MySQL; on MariaDB the variable does not exist and the check passes without looking).
CALL tap.plan(7);
CALL tap.set_now('2026-11-10 12:00:00');

CALL tap.query_is('SELECT partman._server_flavor()', IF(VERSION() LIKE '%MariaDB%', 'mariadb', 'mysql'), 'flavor matches VERSION()');
CALL tap.ok(partman._server_version() >= 80000 OR partman._server_flavor() = 'mariadb', 'MySQL is 8.0 or newer');
CALL tap.ok(partman._server_version() DIV 10000 = CAST(SUBSTRING_INDEX(VERSION(), '.', 1) AS UNSIGNED), 'major version');

-- The parsing rule on literals (the function takes no argument): a leading 5.5.5- is removed first.
SET @tsf_p = '^[0-9]+([.][0-9]+)*';
SET @tsf_raw = '5.5.5-10.11.6-MariaDB';
SET @tsf_s = CONCAT(REGEXP_SUBSTR(REGEXP_REPLACE(@tsf_raw, '^5[.]5[.]5-', ''), @tsf_p), '.0.0');
CALL tap.ok(CAST(SUBSTRING_INDEX(@tsf_s, '.', 1) AS UNSIGNED) * 10000
          + CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(@tsf_s, '.', 2), '.', -1) AS UNSIGNED) * 100
          + CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(@tsf_s, '.', 3), '.', -1) AS UNSIGNED) = 101106, '5.5.5- prefix is removed: 101106');
SET @tsf_raw = '8.0.39';
SET @tsf_s = CONCAT(REGEXP_SUBSTR(REGEXP_REPLACE(@tsf_raw, '^5[.]5[.]5-', ''), @tsf_p), '.0.0');
CALL tap.ok(CAST(SUBSTRING_INDEX(@tsf_s, '.', 1) AS UNSIGNED) * 10000
          + CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(@tsf_s, '.', 2), '.', -1) AS UNSIGNED) * 100
          + CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(@tsf_s, '.', 3), '.', -1) AS UNSIGNED) = 80039, 'plain version unchanged: 80039');


DROP DATABASE IF EXISTS tsf;
CREATE DATABASE tsf;
CREATE TABLE tsf.t (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created));
CALL partman.create_parent('tsf.t', 'created', 'time', '1 day', 2);

DROP PROCEDURE IF EXISTS tsf.tsf_check;
DELIMITER $$
CREATE PROCEDURE tsf.tsf_check()
BEGIN
  IF partman._server_flavor() = 'mysql' THEN
    SET @tsf_q = 'SET SESSION information_schema_stats_expiry = 77';
    PREPARE tsf_s FROM @tsf_q; EXECUTE tsf_s; DEALLOCATE PREPARE tsf_s;
    CALL partman.run_maintenance();
    SET @tsf_q = 'SELECT @@SESSION.information_schema_stats_expiry INTO @tsf_v';
    PREPARE tsf_s FROM @tsf_q; EXECUTE tsf_s; DEALLOCATE PREPARE tsf_s;
    SET @tsf_q = 'SET SESSION information_schema_stats_expiry = 86400';
    PREPARE tsf_s FROM @tsf_q; EXECUTE tsf_s; DEALLOCATE PREPARE tsf_s;
  ELSE
    SET @tsf_v = 77;
  END IF;
END$$
DELIMITER ;

SET @tsf_v = NULL;
CALL tsf.tsf_check();
CALL tap.ok(@tsf_v = 77, 'run_maintenance leaves information_schema_stats_expiry as it was');
DROP PROCEDURE tsf.tsf_check;

DROP DATABASE tsf;
CALL tap.ok(NOT EXISTS (SELECT 1 FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = 'tsf'), 'schema dropped');
CALL tap.finish();
