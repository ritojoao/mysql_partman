CREATE TABLE IF NOT EXISTS part_settings (
  name        VARCHAR(64)  NOT NULL PRIMARY KEY,
  value       VARCHAR(255) NOT NULL,
  description VARCHAR(255) NULL
) ENGINE = InnoDB;

INSERT IGNORE INTO part_settings (name, value, description) VALUES
  ('maintenance_wait',   '0',   'seconds to sleep between tables during run_maintenance'),
  ('analyze',            'off', 'on = analyze the partition that has just stopped being current (ALTER TABLE ... ANALYZE PARTITION) after maintenance creates partitions; part_config.analyze_new_partition and the p_analyze argument override it'),
  ('skip_read_only',     'on',  'on = maintenance does nothing while the server is read only'),
  ('log_retention_days', '90',  'part_log rows older than this are purged'),
  ('default_premake',    '4',   'premake used by create_parent and create_partition when none is given'),
  ('test_hooks',         'off', 'on = the test hooks (session variables partman_test_*) are honoured; for the test suite only'),
  ('schema_lock_wait',   '60',  'seconds run_maintenance_schema waits for another maintenance run before it skips');

