-- Manifest of the cold tier: one row per exported partition and format (see docs/design_tiered_storage.md).
CREATE TABLE IF NOT EXISTS part_export (
  id             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  parent_schema  VARCHAR(64)   NOT NULL,
  parent_table   VARCHAR(64)   NOT NULL,
  partition_name VARCHAR(64)   NOT NULL,
  archive_schema VARCHAR(64)   NULL COMMENT 'NULL when the export read the live partition',
  archive_table  VARCHAR(64)   NULL,
  target_uri     VARCHAR(1024) NULL COMMENT 'object prefix or file path written',
  format         VARCHAR(8)    NOT NULL COMMENT 'csv, text, or the format a client script reported (parquet)',
  rows_table     BIGINT UNSIGNED NULL COMMENT 'COUNT(*) of the source before the export',
  rows_exported  BIGINT UNSIGNED NULL COMMENT 'rows the export reported (ROW_COUNT() or the script)',
  status         ENUM('exported','verified','failed') NOT NULL DEFAULT 'exported' COMMENT 'exported = started, not yet checked',
  error          TEXT          NULL,
  started_at     DATETIME      NOT NULL DEFAULT CURRENT_TIMESTAMP,
  finished_at    DATETIME      NULL,
  UNIQUE KEY uk_export (parent_schema, parent_table, partition_name, format),
  KEY ix_status (parent_schema, parent_table, status, finished_at)
) ENGINE = InnoDB;
