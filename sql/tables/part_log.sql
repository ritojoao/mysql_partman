CREATE TABLE IF NOT EXISTS part_log (
  id           BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  logged_at    DATETIME(3)  NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  config_id    INT UNSIGNED NULL,
  table_schema VARCHAR(64)  NULL,
  table_name   VARCHAR(64)  NULL,
  action       VARCHAR(32)  NOT NULL COMMENT 'create_parent, premake, retention, check_pmax, maintenance',
  status       VARCHAR(16)  NOT NULL COMMENT 'ok, dry_run, retry, error, alert, skip',
  statement    TEXT         NULL,
  message      TEXT         NULL,
  KEY ix_logged_at (logged_at),
  KEY ix_table (table_schema, table_name, logged_at)
) ENGINE = InnoDB;

