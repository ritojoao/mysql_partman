DROP FUNCTION IF EXISTS _skip_reason;

DELIMITER $$

-- Why scheduled maintenance must not run on this server, or NULL when it may. The caller reads the inputs;
-- the decision is here so that a test can cover it without a read-only server or a Group Replication cluster.
--   p_read_only, p_super_read_only, p_innodb_read_only   @@GLOBAL values (innodb_read_only is 1 on an Aurora reader)
--   p_gr_role   MEMBER_ROLE of this server in performance_schema.replication_group_members; NULL when the table
--               has no row for it, is empty or cannot be read (not a group member: no decision from the group).
--               Any role but PRIMARY, an empty one (member still joining or recovering) included, skips.
CREATE FUNCTION _skip_reason(p_read_only TINYINT, p_super_read_only TINYINT, p_innodb_read_only TINYINT,
                             p_gr_role VARCHAR(16)) RETURNS VARCHAR(255)
  DETERMINISTIC NO SQL
RETURN CASE
         WHEN COALESCE(p_read_only, 0) = 1 OR COALESCE(p_super_read_only, 0) = 1 OR COALESCE(p_innodb_read_only, 0) = 1
           THEN 'server is read only (setting skip_read_only is on); nothing done'
         WHEN p_gr_role IS NOT NULL AND UPPER(p_gr_role) <> 'PRIMARY'
           THEN CONCAT('Group Replication member is not PRIMARY (role ', IF(p_gr_role = '', 'none', LOWER(p_gr_role)),
                       '; setting skip_read_only is on); nothing done')
         ELSE NULL
       END$$

DELIMITER ;
