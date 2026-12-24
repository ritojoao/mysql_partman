-- Refuse an unsupported server version, and a part_config from an older release (run the update script first).
DROP PROCEDURE IF EXISTS _guard;

DELIMITER $$

CREATE PROCEDURE _guard()
BEGIN
  DECLARE v_ver VARCHAR(100);
  DECLARE v_major INT;
  DECLARE v_minor INT;
  -- Parsed inline: _server_version() does not exist yet on a fresh install.
  SET v_ver = VERSION();
  IF v_ver LIKE '5.5.5-%' THEN
    SET v_ver = SUBSTRING(v_ver, 7);
  END IF;
  SET v_major = CAST(SUBSTRING_INDEX(v_ver, '.', 1) AS UNSIGNED);
  SET v_minor = CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(v_ver, '.', 2), '.', -1) AS UNSIGNED);
  -- A lower bound only: newer majors (MariaDB 11.8, 12.x, MySQL 9) pass. CI tests MariaDB 10.11 and 11.4, and MySQL 8.0.39, 8.4 and latest.
  IF (VERSION() LIKE '%MariaDB%' AND (v_major < 10 OR (v_major = 10 AND v_minor < 11)))
     OR (VERSION() NOT LIKE '%MariaDB%' AND v_major < 8) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: requires MySQL 8.0+ or MariaDB 10.11+';
  END IF;
  -- Routines keep the sql_mode of the session that creates them: ORACLE changes the CREATE PROCEDURE grammar and
  -- NO_BACKSLASH_ESCAPES changes the meaning of string literals such as '\\1'. ('_' in LIKE matches the underscore.)
  IF @@SESSION.sql_mode LIKE '%ORACLE%' OR @@SESSION.sql_mode LIKE '%NO_BACKSLASH_ESCAPES%' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: install needs a sql_mode without ORACLE and NO_BACKSLASH_ESCAPES';
  END IF;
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
  -- The update adds ix_config_run last: a run that stopped before it left the columns but not the index.
  IF EXISTS (SELECT 1 FROM information_schema.TABLES
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_log')
     AND NOT EXISTS (SELECT 1 FROM information_schema.STATISTICS
                      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_log'
                        AND INDEX_NAME = 'ix_config_run') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_log has an older layout (index ix_config_run missing); finish updates/mysql_partman--0.8.0--0.9.0.sql';
  END IF;
  -- 0.9.0--1.0.0 changes no table: there is no layout to check for it.
  -- 1.1.0--1.2.0 changes no table: there is no layout to check for it.
  -- 1.2.0--1.3.0 changes no table: there is no layout to check for it.
  -- 1.0.0--1.1.0 adds export_target, export_format and export_warm_retention: the routines name them, so the update comes first.
  IF EXISTS (SELECT 1 FROM information_schema.TABLES
              WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config')
     AND NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'
                        AND COLUMN_NAME = 'export_warm_retention') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'partman: part_config has an older layout; apply updates/mysql_partman--1.0.0--1.1.0.sql first';
  END IF;
END$$

DELIMITER ;

CALL _guard();
DROP PROCEDURE _guard;
