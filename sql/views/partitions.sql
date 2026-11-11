-- Every partition of every managed table with its bounds. time tables: 'YYYY-MM-DD hh:mm:ss' ('YYYY-MM-DD' for
-- a DATE column); a TIMESTAMP table shows the bounds in the time zone of the table (part_config.time_zone,
-- converted from the session zone with CONVERT_TZ, so a named zone needs the time zone tables), an epoch
-- table in UTC, both as date-times, not as the integers stored. id tables: an integer. No quotes.
-- lower_bound is NULL for the first partition, upper_bound is NULL for pmax. Same columns as show_partitions
-- without is_current, which needs the data (a view cannot read it). Row and byte figures are the estimates
-- of information_schema; with subpartitions they are the sums over the subpartitions of the partition.
-- A custom encoder table (range_columns_custom) shows the bounds as stored, without quotes: a view cannot call the
-- user function time_decoder (show_partitions and the other procedures decode them).
-- A LIST layout (one id per partition): lower_bound is the value and upper_bound the
-- value + 1.
CREATE OR REPLACE VIEW partitions AS
SELECT x.table_schema, x.table_name, x.`position`, x.partition_name,
       CASE WHEN x.is_list THEN x.upper_txt
            ELSE LAG(x.upper_txt) OVER (PARTITION BY x.cid ORDER BY x.`position`) END AS lower_bound,
       CASE WHEN x.is_list THEN CAST(CAST(x.upper_txt AS SIGNED) + 1 AS CHAR) ELSE x.upper_txt END AS upper_bound,
       x.table_rows, x.data_bytes, x.index_bytes, x.is_pmax
  FROM (SELECT c.id AS cid, c.table_schema, c.table_name,
               p.PARTITION_ORDINAL_POSITION AS `position`,
               p.PARTITION_NAME AS partition_name,
               CASE WHEN MAX(p.PARTITION_DESCRIPTION) = 'MAXVALUE' THEN NULL
                    WHEN c.partition_type = 'time' AND c.partition_method NOT IN ('range_columns', 'range_columns_custom')
                      THEN DATE_FORMAT(_bound_to_time(MAX(p.PARTITION_DESCRIPTION), c.partition_method, c.epoch, c.time_zone),
                                       '%Y-%m-%d %H:%i:%s')
                    ELSE TRIM(BOTH '''' FROM MAX(p.PARTITION_DESCRIPTION)) END AS upper_txt,
               CAST(SUM(p.TABLE_ROWS) AS UNSIGNED) AS table_rows,
               CAST(SUM(p.DATA_LENGTH) AS UNSIGNED) AS data_bytes,
               CAST(SUM(p.INDEX_LENGTH) AS UNSIGNED) AS index_bytes,
               (MAX(p.PARTITION_DESCRIPTION) = 'MAXVALUE') AS is_pmax,
               (c.partition_method = 'list_columns') AS is_list
          FROM part_config AS c
          JOIN information_schema.PARTITIONS AS p
            ON p.TABLE_SCHEMA = c.table_schema AND p.TABLE_NAME = c.table_name
         WHERE p.PARTITION_NAME IS NOT NULL
         GROUP BY c.id, p.PARTITION_ORDINAL_POSITION, p.PARTITION_NAME) AS x;
