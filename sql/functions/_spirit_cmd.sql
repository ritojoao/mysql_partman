DROP FUNCTION IF EXISTS _spirit_cmd;

DELIMITER $$

-- The spirit command line printed by create_partition with dry_run (spirit needs MySQL 8.0+; the caller
-- prints it on MySQL only). Host, user and password are placeholders in single quotes: replace them. Names
-- and clause are single-quoted for a POSIX shell. Not run by CI: check the spirit docs for flags.
-- Any NULL argument gives NULL.
CREATE FUNCTION _spirit_cmd(p_schema VARCHAR(64), p_table VARCHAR(64), p_clause TEXT) RETURNS TEXT
  DETERMINISTIC NO SQL
RETURN CONCAT('spirit --host=''<host:port>'' --username=''<user>'' --password=''<password>'' --database=',
              _shell_quote(p_schema), ' --table=', _shell_quote(p_table), ' --alter=', _shell_quote(p_clause))$$

DELIMITER ;
