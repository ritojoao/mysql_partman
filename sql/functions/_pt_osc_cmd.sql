DROP FUNCTION IF EXISTS _pt_osc_cmd;

DELIMITER $$

-- The pt-online-schema-change command line printed by create_partition with dry_run; the clause and the
-- DSN are each one single-quoted word. A comma in the schema or table name cannot be written in a DSN
-- (check the pt-online-schema-change docs), so the result is NULL then, and for any NULL argument.
CREATE FUNCTION _pt_osc_cmd(p_schema VARCHAR(64), p_table VARCHAR(64), p_clause TEXT) RETURNS TEXT
  DETERMINISTIC NO SQL
RETURN IF(LOCATE(',', p_schema) > 0 OR LOCATE(',', p_table) > 0, NULL,
          CONCAT('pt-online-schema-change --alter ', _shell_quote(p_clause), ' ',
                 _shell_quote(CONCAT('D=', p_schema, ',t=', p_table)), ' --execute'))$$

DELIMITER ;
