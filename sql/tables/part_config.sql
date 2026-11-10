CREATE TABLE IF NOT EXISTS part_config (
  id                     INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  table_schema           VARCHAR(64)  NOT NULL,
  table_name             VARCHAR(64)  NOT NULL,
  control_column         VARCHAR(64)  NOT NULL,
  control_type           VARCHAR(16)  NOT NULL COMMENT 'DATA_TYPE of control_column',
  partition_type         ENUM('time','id') NOT NULL,
  partition_interval     VARCHAR(32)  NOT NULL COMMENT '''1 day'', ''1 week'', ''1 month'', ''1 year'' or an integer for id',
  premake                INT UNSIGNED NOT NULL DEFAULT 4 COMMENT 'partitions kept ahead of the current one',
  retention              VARCHAR(32)  NULL COMMENT 'same format as partition_interval; NULL keeps everything',
  retention_keep_table   TINYINT(1)   NOT NULL DEFAULT 0 COMMENT '1 = EXCHANGE expired partitions into archive tables instead of dropping the data',
  retention_schema       VARCHAR(64)  NULL COMMENT 'schema for archive tables; NULL = same schema as the parent',
  max_partitions_per_run INT UNSIGNED NOT NULL DEFAULT 100 COMMENT 'refuse to create more partitions than this in one run',
  lock_wait_timeout      INT UNSIGNED NOT NULL DEFAULT 5 COMMENT 'seconds, applied to every statement maintenance runs',
  lock_retries           INT UNSIGNED NOT NULL DEFAULT 3 COMMENT 'extra attempts after a lock wait timeout',
  lock_retry_sleep       INT UNSIGNED NOT NULL DEFAULT 2 COMMENT 'seconds between attempts',
  automatic_maintenance  TINYINT(1)   NOT NULL DEFAULT 1 COMMENT '0 = skipped by run_maintenance()',
  last_run_at            DATETIME     NULL,
  created_at             DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  UNIQUE KEY uk_table (table_schema, table_name)
) ENGINE = InnoDB;

