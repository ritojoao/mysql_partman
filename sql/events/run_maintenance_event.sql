-- Hourly maintenance. Needs event_scheduler=ON (the default since MySQL 8.0; OFF in RDS and Aurora parameter groups).
-- Events are created disabled on replicas, so only the primary runs it.
CREATE EVENT IF NOT EXISTS run_maintenance_event
  ON SCHEDULE EVERY 1 HOUR
  ON COMPLETION PRESERVE
  COMMENT 'mysql_partman: CALL partman.run_maintenance()'
  DO CALL partman.run_maintenance();
