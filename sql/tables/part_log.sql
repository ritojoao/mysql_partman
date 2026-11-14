CREATE TABLE IF NOT EXISTS part_log (
  id           BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  logged_at    DATETIME(3)  NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  config_id    INT UNSIGNED NULL,
  table_schema VARCHAR(64)  NULL,
  table_name   VARCHAR(64)  NULL,
  action       VARCHAR(32)  NOT NULL COMMENT 'create_parent, create_partition, premake, retention, check_pmax, analyze, gap_fill, partition_data, undo, config_cleanup, maintenance, export, export_drop, restore',
  status       VARCHAR(16)  NOT NULL COMMENT 'ok, dry_run, retry, error, alert, skip, skipped',
  statement    TEXT         NULL,
  message      TEXT         NULL,
  run_id       BIGINT UNSIGNED NULL COMMENT 'maintenance run that wrote the row',
  KEY ix_logged_at (logged_at),
  KEY ix_table (table_schema, table_name, logged_at),
  KEY ix_run (run_id),
  -- The status view looks up rows by config_id: the latest run_id of a table, and its rows of one status in the last
  -- 24 hours. config_id and run_id give the latest run; status and logged_at make the 24 hour counts covering.
  KEY ix_config_run (config_id, run_id, status, logged_at)
) ENGINE = InnoDB;
