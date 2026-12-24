-- One row per managed table, for monitoring and exporters. Figures from partitions and the log are
-- estimates or counts of the moment you read; nothing is scanned.
--   partitions              count, pmax included (subpartitions are not counted; rows are summed over them)
--   premade                 partitions after the current one, pmax not counted. Time: whose lower bound is
--                           after now (UTC for epoch and UUID tables; part_config.time_zone for DATE, DATETIME and text
--                           tables that have one). Id: after the last partition that holds rows, pmax included (estimates).
--                           A custom encoder table (range_columns_custom) shows NULL: a view cannot call time_decoder.
--   pmax_rows_estimate      estimated rows in pmax; check_default gives an exact answer
--                           MySQL 8 computes the InnoDB statistics of every partition whose TABLE_ROWS it reads, so a time table
--                           reads it for pmax only (an id table needs the rows of every partition for premade)
--   oldest_partition        first partition; newest_partition: the last one before pmax (the last one without pmax)
--   last_status             worst status logged for the table in its latest maintenance run (NULL: none); ranked
--                           ok, dry_run, skip, skipped, retry, alert, error
--   errors_24h, alerts_24h  part_log rows with that status in the last 24 hours (manual calls included)
--   event_scheduler         @@event_scheduler of the server (ON, OFF or DISABLED); the maintenance event needs ON
--   partitions_left         distance to the 8192 limit; with subpartitions, each partition counts as many as it has
CREATE OR REPLACE VIEW status AS
SELECT c.table_schema, c.table_name,
       COALESCE(a.n_parts, 0) AS `partitions`,
       CASE WHEN c.partition_method = 'range_columns_custom' THEN NULL
            WHEN c.partition_type = 'time' THEN COALESCE(a.n_future_time, 0)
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
       8192 - COALESCE(a.n_parts, 0) * COALESCE(c.sub_partitions, 1) AS partitions_left,
       _event_scheduler() AS event_scheduler
  FROM part_config AS c
  LEFT JOIN (SELECT y.cid,
                    COUNT(*) AS n_parts,
                    SUM(CASE WHEN y.is_pmax THEN y.table_rows END) AS pmax_rows,
                    MAX(CASE WHEN y.pos = 1 THEN y.name END) AS oldest,
                    MAX(CASE WHEN y.pos = y.total - y.hp THEN y.name END) AS newest,
                    SUM(CASE WHEN NOT y.is_pmax AND y.ptype = 'time' AND y.lower_desc IS NOT NULL
                              AND CASE WHEN y.ptype = 'time' AND y.lower_desc <> 'MAXVALUE'
                                       THEN _bound_to_time(y.lower_desc, y.pm, y.ep, NULL) END
                                  -- bounds that are wall clock literals of the table's zone need "now" in that zone
                                  > COALESCE(CASE WHEN y.pm IN ('range_columns', 'range_columns_text', 'range_to_days',
                                                               'range_to_seconds', 'range_year')
                                                  THEN CONVERT_TZ(UTC_TIMESTAMP(), '+00:00', y.tz) END,
                                             _time_now(y.pm))
                             THEN 1 ELSE 0 END) AS n_future_time,
                    SUM(CASE WHEN NOT y.is_pmax AND y.ptype = 'id' AND y.pos > y.last_rows_pos THEN 1 ELSE 0 END)
                      AS n_after_rows
               FROM (SELECT z.cid, z.ptype, z.pm, z.ep, z.tz, z.hp, z.pos, z.name,
                            (z.descr = 'MAXVALUE') AS is_pmax,
                            z.table_rows,
                            LAG(z.descr) OVER w AS lower_desc,
                            COUNT(*) OVER (PARTITION BY z.cid) AS total,
                            COALESCE(MAX(CASE WHEN z.table_rows > 0 THEN z.pos END) OVER (PARTITION BY z.cid), 0)
                              AS last_rows_pos
                       FROM (SELECT c2.id AS cid, c2.partition_type AS ptype,
                                    c2.partition_method AS pm, c2.epoch AS ep, c2.time_zone AS tz, c2.has_pmax AS hp,
                                    p.PARTITION_ORDINAL_POSITION AS pos,
                                    p.PARTITION_NAME AS name,
                                    MAX(p.PARTITION_DESCRIPTION) AS descr,
                                    SUM(CASE WHEN c2.partition_type = 'id' OR p.PARTITION_DESCRIPTION = 'MAXVALUE'
                                             THEN p.TABLE_ROWS END) AS table_rows
                               FROM part_config AS c2
                               JOIN information_schema.PARTITIONS AS p
                                 ON p.TABLE_SCHEMA = c2.table_schema AND p.TABLE_NAME = c2.table_name
                              WHERE p.PARTITION_NAME IS NOT NULL
                              GROUP BY c2.id, c2.partition_type, c2.partition_method, c2.epoch, c2.time_zone, c2.has_pmax,
                                       p.PARTITION_ORDINAL_POSITION, p.PARTITION_NAME) AS z
                     WINDOW w AS (PARTITION BY z.cid ORDER BY z.pos)) AS y
              GROUP BY y.cid) AS a ON a.cid = c.id;
