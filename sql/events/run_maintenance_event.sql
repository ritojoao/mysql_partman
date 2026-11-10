-- Hourly maintenance. Needs event_scheduler=ON, which is off by default.
-- Events are created disabled on replicas, so only the primary runs it.
CREATE EVENT IF NOT EXISTS run_maintenance_event
  ON SCHEDULE EVERY 1 HOUR
  ON COMPLETION PRESERVE
  COMMENT 'mysql_partman: CALL partman.run_maintenance()'
  DO CALL partman.run_maintenance();
