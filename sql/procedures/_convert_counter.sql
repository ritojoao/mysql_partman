DROP PROCEDURE IF EXISTS _convert_counter;

DELIMITER $$

-- The AUTO_INCREMENT counter of schema.table, read fresh (information_schema_stats_expiry = 0 on MySQL, restored).
-- NULL when the table has no counter.
CREATE PROCEDURE _convert_counter(IN p_schema VARCHAR(64), IN p_table VARCHAR(64), OUT p_counter BIGINT UNSIGNED)
BEGIN
  DECLARE v_old BIGINT;

  SET p_counter = NULL;
  IF _server_flavor() = 'mysql' THEN
    SET @partman_cq = 'SELECT @@SESSION.information_schema_stats_expiry INTO @partman_cv';
    PREPARE partman_cq FROM @partman_cq;
    EXECUTE partman_cq;
    DEALLOCATE PREPARE partman_cq;
    SET v_old = @partman_cv;
    SET @partman_cq = 'SET SESSION information_schema_stats_expiry = 0';
    PREPARE partman_cq FROM @partman_cq;
    EXECUTE partman_cq;
    DEALLOCATE PREPARE partman_cq;
  END IF;
  SELECT AUTO_INCREMENT INTO p_counter FROM information_schema.TABLES
   WHERE TABLE_SCHEMA = p_schema AND TABLE_NAME = p_table;
  IF _server_flavor() = 'mysql' THEN
    SET @partman_cq = CONCAT('SET SESSION information_schema_stats_expiry = ', COALESCE(v_old, 86400));
    PREPARE partman_cq FROM @partman_cq;
    EXECUTE partman_cq;
    DEALLOCATE PREPARE partman_cq;
  END IF;
  SET @partman_cq = NULL;
END$$

DELIMITER ;
