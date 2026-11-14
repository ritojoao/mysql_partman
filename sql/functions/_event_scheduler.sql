DROP FUNCTION IF EXISTS _event_scheduler;

DELIMITER $$

-- State of the server event scheduler (ON, OFF or DISABLED), for the status view (a view cannot hold a variable).
CREATE FUNCTION _event_scheduler() RETURNS VARCHAR(16)
  NOT DETERMINISTIC NO SQL
RETURN @@GLOBAL.event_scheduler$$

DELIMITER ;
