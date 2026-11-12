CREATE TABLE IF NOT EXISTS part_async_queue (
  id           BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  table_schema VARCHAR(64)  NOT NULL,
  table_name   VARCHAR(64)  NOT NULL,
  options      JSON         NULL COMMENT 'options passed to partition_data_proc (pmax drain)',
  status       ENUM('pending','running','done','failed','cancelled') NOT NULL DEFAULT 'pending',
  requested_at DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  started_at   DATETIME     NULL,
  finished_at  DATETIME     NULL,
  runs         INT UNSIGNED NOT NULL DEFAULT 0 COMMENT 'times the worker started this job',
  resumes      TINYINT UNSIGNED NOT NULL DEFAULT 0 COMMENT 'times a worker took this job over from a worker that stopped during the run',
  message      TEXT         NULL COMMENT 'last outcome: error text of a failed job',
  KEY ix_status (status, id)
) ENGINE = InnoDB;
