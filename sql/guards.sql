-- Refuse to continue on a part_config from an older release: run the update script first.
DROP PROCEDURE IF EXISTS _guard;

DELIMITER $$

CREATE PROCEDURE _guard()
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.TABLES
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config')
     AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                        AND COLUMN_NAME = 'maintenance_last_run') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--0.2.0--0.3.0.sql first';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.TABLES
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config')
     AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                        AND COLUMN_NAME = 'partition_method') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--0.4.0--0.5.0.sql first';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.TABLES
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config')
     AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                        AND COLUMN_NAME = 'partition_data_in_progress') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--0.5.0--0.6.0.sql first';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.TABLES
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config')
     AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                        AND COLUMN_NAME = 'datetime_string') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--0.6.0--0.7.0.sql first';
  END IF;
  -- 0.7.0--0.8.0 changes no table: there is no layout to check for it.
  -- 0.8.0--0.9.0 adds time_encoder and time_decoder: the routines name them, so the update comes first.
  IF EXISTS (SELECT 1 FROM information_schema.TABLES
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config')
     AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                        AND COLUMN_NAME = 'time_decoder') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--0.8.0--0.9.0.sql first';
  END IF;
END$$

DELIMITER ;

CALL _guard();
DROP PROCEDURE _guard;
