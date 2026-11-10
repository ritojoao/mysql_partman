DROP FUNCTION IF EXISTS _gh_ost_cmd;

DELIMITER $$

-- The gh-ost command line printed by create_partition with dry_run; names and clause are single-quoted
-- for a POSIX shell. Not run by CI: check the gh-ost docs for flags. Any NULL argument gives NULL.
CREATE FUNCTION _gh_ost_cmd(p_schema VARCHAR(64), p_table VARCHAR(64), p_clause TEXT) RETURNS TEXT
  DETERMINISTIC NO SQL
RETURN CONCAT('gh-ost --database=', _shell_quote(p_schema), ' --table=', _shell_quote(p_table),
              ' --alter=', _shell_quote(p_clause), ' --execute')$$

DELIMITER ;
