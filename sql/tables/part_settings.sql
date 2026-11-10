CREATE TABLE IF NOT EXISTS part_settings (
  name        VARCHAR(64)  NOT NULL PRIMARY KEY,
  value       VARCHAR(255) NOT NULL,
  description VARCHAR(255) NULL
) ENGINE = InnoDB;

INSERT IGNORE INTO part_settings (name, value, description) VALUES
  ('maintenance_wait',   '0',   'seconds to wait for the maintenance lock; 0 = skip the run if it is held'),
  ('analyze',            'off', 'on = ANALYZE TABLE after maintenance changes a table'),
  ('skip_read_only',     'on',  'on = maintenance does nothing while the server is read only'),
  ('log_retention_days', '90',  'part_log rows older than this are purged'),
  ('default_premake',    '4',   'premake used by create_parent when p_premake is NULL');

