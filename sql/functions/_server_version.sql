DROP FUNCTION IF EXISTS _server_version;

DELIMITER $$

-- Server version as major * 10000 + minor * 100 + patch, from VERSION() up to the first character that is not a
-- digit or a dot: 8.0.39 gives 80039, 11.4.2-MariaDB gives 110402. Missing parts count as 0. A leading '5.5.5-'
-- (the MariaDB replication prefix, as in 5.5.5-10.11.6-MariaDB) is removed first, as guards.sql does.
CREATE FUNCTION _server_version() RETURNS INT
  DETERMINISTIC NO SQL
RETURN CAST(SUBSTRING_INDEX(CONCAT(REGEXP_SUBSTR(REGEXP_REPLACE(VERSION(), '^5[.]5[.]5-', ''), '^[0-9]+([.][0-9]+)*'), '.0.0'), '.', 1) AS UNSIGNED) * 10000
     + CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(CONCAT(REGEXP_SUBSTR(REGEXP_REPLACE(VERSION(), '^5[.]5[.]5-', ''), '^[0-9]+([.][0-9]+)*'), '.0.0'), '.', 2), '.', -1) AS UNSIGNED) * 100
     + CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(CONCAT(REGEXP_SUBSTR(REGEXP_REPLACE(VERSION(), '^5[.]5[.]5-', ''), '^[0-9]+([.][0-9]+)*'), '.0.0'), '.', 3), '.', -1) AS UNSIGNED)$$

DELIMITER ;
