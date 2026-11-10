-- Every partition of every managed table with its bounds as MySQL stores them (time: 'YYYY-MM-DD hh:mm:ss'
-- or 'YYYY-MM-DD' for a DATE column, without quotes; id: an integer). lower_bound is NULL for the first
-- partition, upper_bound is NULL for pmax. Same columns as show_partitions without is_current, which needs
-- the data (a view cannot read it). Row and byte figures are the estimates of information_schema.
CREATE OR REPLACE VIEW partitions AS
SELECT x.table_schema, x.table_name, x.`position`, x.partition_name,
       x.lower_bound, x.upper_bound, x.table_rows, x.data_bytes, x.index_bytes, x.is_pmax
  FROM (SELECT c.table_schema, c.table_name,
               p.PARTITION_ORDINAL_POSITION AS `position`,
               p.PARTITION_NAME AS partition_name,
               LAG(TRIM(BOTH '''' FROM p.PARTITION_DESCRIPTION))
                 OVER (PARTITION BY c.id ORDER BY p.PARTITION_ORDINAL_POSITION) AS lower_bound,
               CASE WHEN p.PARTITION_DESCRIPTION = 'MAXVALUE' THEN NULL
                    ELSE TRIM(BOTH '''' FROM p.PARTITION_DESCRIPTION) END AS upper_bound,
               p.TABLE_ROWS AS table_rows,
               p.DATA_LENGTH AS data_bytes,
               p.INDEX_LENGTH AS index_bytes,
               (p.PARTITION_DESCRIPTION = 'MAXVALUE') AS is_pmax
          FROM part_config AS c
          JOIN information_schema.PARTITIONS AS p
            ON p.TABLE_SCHEMA = c.table_schema AND p.TABLE_NAME = c.table_name
         WHERE p.PARTITION_NAME IS NOT NULL) AS x;
