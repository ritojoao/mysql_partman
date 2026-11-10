-- Clean slate before each test file (run by tests/run.sh).
-- Keep the settings below equal to the defaults seeded in sql/tables/part_settings.sql.
DROP TRIGGER IF EXISTS partman.tap_boom;
DROP DATABASE IF EXISTS t;
CREATE DATABASE t;
-- tablespace left by a failed tests/test-tablespace.sql (DROP TABLESPACE has no IF EXISTS)
SET @tap_q = IF(EXISTS (SELECT 1 FROM information_schema.INNODB_TABLESPACES WHERE NAME = 'mpm_ts'),
                'DROP TABLESPACE mpm_ts', 'DO 0');
PREPARE tap_q FROM @tap_q;
EXECUTE tap_q;
DEALLOCATE PREPARE tap_q;
DROP DATABASE IF EXISTS t_archive;
CREATE DATABASE t_archive;
TRUNCATE partman.part_config;
TRUNCATE partman.part_log;
TRUNCATE partman.part_settings;
INSERT INTO partman.part_settings (name, value) VALUES
  ('maintenance_wait', '0'),
  ('analyze', 'off'),
  ('skip_read_only', 'on'),
  ('log_retention_days', '90'),
  ('default_premake', '4');
