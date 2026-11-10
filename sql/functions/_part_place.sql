DROP FUNCTION IF EXISTS _part_place;

DELIMITER $$

-- The placement clauses that follow VALUES ... of one new partition: ' DATA DIRECTORY = ''/path'' TABLESPACE = `ts`'.
-- With subpartitions the options belong to the subpartitions, so they are written out as an explicit list named
-- like the server names them (<partition>sp0, <partition>sp1, ...). No placement: '' (the server's defaults).
--   p_subs   subpartitions per partition; NULL or 0 = none
CREATE FUNCTION _part_place(p_name VARCHAR(64), p_subs INT, p_tablespace VARCHAR(64), p_data_dir VARCHAR(255))
  RETURNS TEXT DETERMINISTIC NO SQL
BEGIN
  DECLARE v_opt, v_out TEXT DEFAULT '';
  DECLARE v_i INT DEFAULT 0;

  SET v_opt = CONCAT(IF(p_data_dir IS NULL, '', CONCAT(' DATA DIRECTORY = ', QUOTE(p_data_dir))),
                     IF(p_tablespace IS NULL, '', CONCAT(' TABLESPACE = ', _qi(p_tablespace))));
  IF v_opt = '' THEN
    RETURN '';
  END IF;
  IF COALESCE(p_subs, 0) = 0 THEN
    RETURN v_opt;
  END IF;
  WHILE v_i < p_subs DO
    SET v_out = CONCAT(v_out, IF(v_i > 0, ', ', ''), 'SUBPARTITION ', _qi(CONCAT(p_name, 'sp', v_i)), v_opt);
    SET v_i = v_i + 1;
  END WHILE;
  RETURN CONCAT(' (', v_out, ')');
END$$

DELIMITER ;
