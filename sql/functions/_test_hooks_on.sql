DROP FUNCTION IF EXISTS _test_hooks_on;

DELIMITER $$

-- 1 when the setting test_hooks is 'on', else 0 (also when the row is missing). The test hooks, session variables named
-- @partman_test_*, are honoured only while it is on (see _load_check). Only an account that can write partman.part_settings
-- can turn it on; a session with just EXECUTE cannot, so it cannot fake a server load. The installer seeds it as 'off'.
CREATE FUNCTION _test_hooks_on() RETURNS TINYINT(1)
  READS SQL DATA
RETURN COALESCE(LOWER(_setting('test_hooks')) = 'on', 0)$$

DELIMITER ;
