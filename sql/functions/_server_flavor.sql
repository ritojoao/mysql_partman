DROP FUNCTION IF EXISTS _server_flavor;

DELIMITER $$

-- 'mariadb' on MariaDB, 'mysql' on everything else. System variables that exist on one server only are read in
-- procedures with dynamic SQL, behind this test (a function cannot PREPARE).
CREATE FUNCTION _server_flavor() RETURNS VARCHAR(8)
  DETERMINISTIC NO SQL
RETURN IF(VERSION() LIKE '%MariaDB%', 'mariadb', 'mysql')$$

DELIMITER ;
