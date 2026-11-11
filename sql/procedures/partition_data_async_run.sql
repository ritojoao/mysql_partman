DROP PROCEDURE IF EXISTS partition_data_async_run;

DELIMITER $$

-- Work off the async queue once, in the caller's session: one job, one run of partition_data_proc. The same as
-- one tick of partition_data_async_event, for servers without the event scheduler (some managed services) or to
-- drive the queue from cron. Returns at once when another worker holds the lock or the queue is empty. A job
-- whose run stopped early stays pending: call again. A job that fails does not raise an error here: read status
-- and message in part_async_queue (and the error row in part_log).
CREATE PROCEDURE partition_data_async_run()
BEGIN
  CALL _async_worker();
END$$

DELIMITER ;
