-- A daily partitioned table that nobody looked after: the last partition ended at midnight today, and there is no pmax.
CREATE DATABASE app;
USE app;
DELIMITER $$
CREATE PROCEDURE app.setup_demo()
BEGIN
  DECLARE i INT DEFAULT 6;
  DECLARE parts TEXT DEFAULT '';
  WHILE i >= 0 DO
    SET parts = CONCAT(parts, IF(parts = '', '', ', '),
      'PARTITION p', DATE_FORMAT(CURDATE() - INTERVAL i + 1 DAY, '%Y%m%d'),
      ' VALUES LESS THAN (''', CURDATE() - INTERVAL i DAY, ''')');
    SET i = i - 1;
  END WHILE;
  SET @ddl = CONCAT('CREATE TABLE app.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, ',
    'payload JSON, PRIMARY KEY (id, created_at)) PARTITION BY RANGE COLUMNS (created_at) (', parts, ')');
  PREPARE s FROM @ddl; EXECUTE s; DEALLOCATE PREPARE s;
END$$
DELIMITER ;
CALL app.setup_demo();
DROP PROCEDURE app.setup_demo;
SET SESSION cte_max_recursion_depth = 100000;
INSERT INTO app.events (created_at, payload)
WITH RECURSIVE n (i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < 69999)
SELECT CURDATE() - INTERVAL 7 DAY + INTERVAL FLOOR(i * 8.64) SECOND, JSON_OBJECT('n', i) FROM n;
