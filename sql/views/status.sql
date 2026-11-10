-- One row per managed table, for monitoring and exporters. Figures from partitions and the log are
-- estimates or counts of the moment you read; nothing is scanned.
--   partitions              count, pmax included
--   premade                 partitions after the current one, pmax not counted. Time: whose lower bound is
--                           after now (UTC for epoch tables). Id: after the last partition that holds rows (estimates).
--   pmax_rows_estimate      estimated rows in pmax; check_default gives an exact answer
--   oldest_partition        first partition; newest_partition: the last one before pmax (the last one without pmax)
--   last_status             worst status logged for the table in its latest maintenance run (NULL: none); ranked
--                           ok, dry_run, skip, skipped, retry, alert, error
--   errors_24h, alerts_24h  part_log rows with that status in the last 24 hours (manual calls included)
--   partitions_left         distance to the 8192 limit
CREATE OR REPLACE VIEW status AS
SELECT c.table_schema, c.table_name,
       COALESCE(a.n_parts, 0) AS `partitions`,
       CASE WHEN c.partition_type = 'time' THEN COALESCE(a.n_future_time, 0)
            ELSE COALESCE(a.n_after_rows, 0) END AS premade,
       c.premake,
       a.pmax_rows AS pmax_rows_estimate,
       a.oldest AS oldest_partition,
       a.newest AS newest_partition,
       c.maintenance_last_run,
       TIMESTAMPDIFF(SECOND, c.maintenance_last_run, NOW()) AS seconds_since_last_run,
       (SELECT ELT(MAX(FIELD(l.status, 'ok', 'dry_run', 'skip', 'skipped', 'retry', 'alert', 'error')),
                   'ok', 'dry_run', 'skip', 'skipped', 'retry', 'alert', 'error')
          FROM part_log AS l
         WHERE l.config_id = c.id
           AND l.run_id = (SELECT MAX(l2.run_id) FROM part_log AS l2 WHERE l2.config_id = c.id)) AS last_status,
       (SELECT COUNT(*) FROM part_log AS l
         WHERE l.config_id = c.id AND l.status = 'error' AND l.logged_at > NOW() - INTERVAL 1 DAY) AS errors_24h,
       (SELECT COUNT(*) FROM part_log AS l
         WHERE l.config_id = c.id AND l.status = 'alert' AND l.logged_at > NOW() - INTERVAL 1 DAY) AS alerts_24h,
       8192 - COALESCE(a.n_parts, 0) AS partitions_left
  FROM part_config AS c
  LEFT JOIN (SELECT y.cid,
                    COUNT(*) AS n_parts,
                    SUM(CASE WHEN y.is_pmax THEN y.table_rows END) AS pmax_rows,
                    MAX(CASE WHEN y.pos = 1 THEN y.name END) AS oldest,
                    MAX(CASE WHEN y.pos = y.total - y.hp THEN y.name END) AS newest,
                    SUM(CASE WHEN NOT y.is_pmax AND y.ptype = 'time' AND y.lower_desc IS NOT NULL
                              AND CASE WHEN y.ptype = 'time' AND y.lower_desc <> 'MAXVALUE'
                                       THEN _bound_to_time(y.lower_desc, y.pm, y.ep, NULL) END > _time_now(y.pm)
                             THEN 1 ELSE 0 END) AS n_future_time,
                    SUM(CASE WHEN NOT y.is_pmax AND y.ptype = 'id' AND y.pos > y.last_rows_pos THEN 1 ELSE 0 END)
                      AS n_after_rows
               FROM (SELECT c2.id AS cid, c2.partition_type AS ptype,
                            c2.partition_method AS pm, c2.epoch AS ep, c2.has_pmax AS hp,
                            p.PARTITION_ORDINAL_POSITION AS pos,
                            p.PARTITION_NAME AS name,
                            (p.PARTITION_DESCRIPTION = 'MAXVALUE') AS is_pmax,
                            p.TABLE_ROWS AS table_rows,
                            LAG(p.PARTITION_DESCRIPTION) OVER w AS lower_desc,
                            COUNT(*) OVER (PARTITION BY c2.id) AS total,
                            COALESCE(MAX(CASE WHEN p.TABLE_ROWS > 0 AND p.PARTITION_DESCRIPTION <> 'MAXVALUE'
                                              THEN p.PARTITION_ORDINAL_POSITION END) OVER (PARTITION BY c2.id), 0)
                              AS last_rows_pos
                       FROM part_config AS c2
                       JOIN information_schema.PARTITIONS AS p
                         ON p.TABLE_SCHEMA = c2.table_schema AND p.TABLE_NAME = c2.table_name
                      WHERE p.PARTITION_NAME IS NOT NULL
                     WINDOW w AS (PARTITION BY c2.id ORDER BY p.PARTITION_ORDINAL_POSITION)) AS y
              GROUP BY y.cid) AS a ON a.cid = c.id;
