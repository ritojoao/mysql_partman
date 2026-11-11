-- Works off the async queue (partition_data_async) once a minute. Created DISABLED: nothing runs until the owner
-- enables it with ALTER EVENT partman.partition_data_async_event ENABLE. Needs event_scheduler=ON (the default since
-- MySQL 8.0; OFF in RDS and Aurora parameter groups; there call partman.partition_data_async_run() instead).
-- A reinstall keeps the status you set (CREATE EVENT IF NOT EXISTS).
CREATE EVENT IF NOT EXISTS partition_data_async_event
  ON SCHEDULE EVERY 1 MINUTE
  ON COMPLETION PRESERVE
  DISABLE
  COMMENT 'mysql_partman: CALL partman._async_worker()'
  DO CALL partman._async_worker();
