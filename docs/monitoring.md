# Monitoring

What to watch on a server that runs mysql_partman, and how to export it. Everything here reads the
`partman.status` and `partman.partitions` views and the `partman.part_log` table; nothing scans user
tables. Row counts are the estimates of `information_schema`.

## What can go wrong

| failure | effect | signal |
|---|---|---|
| maintenance stopped (event scheduler off, event disabled, definer account dropped or without privileges, server read only) | no new partitions; rows start landing in `pmax` | `seconds_since_last_run` grows |
| maintenance runs and fails | same, for one table | `last_status = 'error'`, `errors_24h > 0` |
| premake too small for the insert rate | rows in `pmax` before the next run | `premade < premake`, `pmax_rows_estimate > 0` |
| rows in `pmax` | next split copies them; above `pmax_repair_max_rows` it is refused | `pmax_rows_estimate > 0`, `alerts_24h > 0` |
| retention blocked by instant columns | table grows | `alerts_24h > 0`, oldest partition older than the retention |
| retention blocked by an archive table that already holds rows, or a failed `EXCHANGE` or `DROP` | table grows | `errors_24h > 0`, `maintenance_last_run` is `NULL` |
| a transaction older than `long_trx_threshold` holds a metadata lock on the table | the whole table is skipped (no premake, no retention); the run goes on with the next table | a `skipped` row in `part_log`; `seconds_since_last_run` grows; not counted in `errors_24h` or `alerts_24h` |
| partition count near the limit | maintenance refuses to create partitions that would pass 8192 and logs an alert | `partitions_left` small, `alerts_24h > 0` |

## Queries

Every action, status and error message is listed in [log_and_errors.md](log_and_errors.md), with more `part_log` queries.

Tables whose maintenance is late (hourly event; two missed runs):

```sql
SELECT table_schema, table_name, maintenance_last_run, seconds_since_last_run
  FROM partman.status
 WHERE seconds_since_last_run > 7200 OR maintenance_last_run IS NULL;
```

`maintenance_last_run` is `NULL` for a table that never ran and for one whose last run failed.

Tables with fewer partitions ahead than configured (`premade` compares the bounds with now in the `time_zone` of
`part_config`; on an id table with rows in `pmax` it is 0):

```sql
SELECT table_schema, table_name, premade, premake
  FROM partman.status
 WHERE premade < premake;
```

Rows in the catch-all partition (estimate; `CALL partman.check_default(TRUE)` counts exactly):

```sql
SELECT table_schema, table_name, pmax_rows_estimate
  FROM partman.status
 WHERE pmax_rows_estimate > 0;
```

Errors and alerts of the last day, with the message:

```sql
SELECT l.logged_at, l.table_schema, l.table_name, l.action, l.status, l.message
  FROM partman.part_log AS l
 WHERE l.status IN ('error', 'alert') AND l.logged_at > NOW() - INTERVAL 1 DAY
 ORDER BY l.logged_at DESC;
```

A row with `config_id` `NULL` belongs to no table, for example a failed or misconfigured `part_log` purge.
`partman.status` does not count it, so read it from `part_log`, as the query above, the cron check and the
`partman_global_alerts_24h` metric below do.

Tables skipped, or runs skipped, in the last day (`skipped`: read-only server or a long transaction;
`skip`: another run held the lock). A read-only skip is logged without a table, so `config_id` is `NULL`:

```sql
SELECT l.logged_at, l.table_schema, l.table_name, l.status, l.message
  FROM partman.part_log AS l
 WHERE l.status IN ('skip', 'skipped') AND l.logged_at > NOW() - INTERVAL 1 DAY
 ORDER BY l.logged_at DESC;
```

`status.last_status` ranks `ok`, `dry_run`, `skip`, `skipped`, `retry`, `alert`, `error`. A `skipped` row of a
whole server (read only, not primary) belongs to no table, so no table shows it: use the query above for those.

Size per partition:

```sql
SELECT table_schema, table_name, partition_name, lower_bound, upper_bound,
       table_rows, data_bytes + index_bytes AS bytes
  FROM partman.partitions
 ORDER BY table_schema, table_name, `position`;
```

Is the scheduler running the event at all:

```sql
SELECT @@event_scheduler;
SELECT EVENT_NAME, STATUS, LAST_EXECUTED
  FROM information_schema.EVENTS
 WHERE EVENT_SCHEMA = 'partman';
```

On a replica the event shows `SLAVESIDE_DISABLED` (`REPLICA_SIDE_DISABLED` since 8.2); that is expected,
partition DDL arrives through replication.

## Monitoring account

```sql
CREATE USER 'partman_monitor'@'%' IDENTIFIED BY '...';
GRANT SELECT ON partman.status      TO 'partman_monitor'@'%';
GRANT SELECT ON partman.partitions  TO 'partman_monitor'@'%';
GRANT SELECT ON partman.part_log    TO 'partman_monitor'@'%';
GRANT SELECT ON partman.part_config TO 'partman_monitor'@'%';
```

The views are `SQL SECURITY DEFINER`, so the account needs `SELECT` on the two views and nothing on
`part_config` or `part_log`. They read `information_schema.PARTITIONS`, which MySQL filters by the
privileges of the account that runs the query, not by those of the view definer. Give the monitoring
account a privilege on the managed tables (for example `SELECT`), or `partitions` shows 0 for the table,
and `premade` and the bounds are empty. `INVOKER` would not change this and would also require `SELECT`
on `part_config` and `part_log`.

Reading `information_schema.PARTITIONS` uses cached statistics
(`information_schema_stats_expiry`, 86400 seconds by default). `pmax_rows_estimate` can therefore be
up to a day old. An exporter session may set `SET SESSION information_schema_stats_expiry = 0` to read
fresh figures; on servers with thousands of partitions keep the scrape interval at a minute or more.

## sql_exporter

Collector file for [sql_exporter](https://github.com/burningalchemist/sql_exporter):

```yaml
collector_name: mysql_partman
min_interval: 60s

metrics:
  - metric_name: partman_partitions
    type: gauge
    help: Partitions of the managed table, pmax included.
    key_labels: [table_schema, table_name]
    values: [partitions]
    query_ref: partman_status

  - metric_name: partman_partitions_left
    type: gauge
    help: Partitions that can still be created before the 8192 limit.
    key_labels: [table_schema, table_name]
    values: [partitions_left]
    query_ref: partman_status

  - metric_name: partman_premade
    type: gauge
    help: Partitions after the current one.
    key_labels: [table_schema, table_name]
    values: [premade]
    query_ref: partman_status

  - metric_name: partman_premake
    type: gauge
    help: Configured premake.
    key_labels: [table_schema, table_name]
    values: [premake]
    query_ref: partman_status

  - metric_name: partman_pmax_rows_estimate
    type: gauge
    help: Estimated rows in the catch-all partition.
    key_labels: [table_schema, table_name]
    values: [pmax_rows_estimate]
    query_ref: partman_status

  - metric_name: partman_seconds_since_last_run
    type: gauge
    help: Seconds since the last successful maintenance of the table; -1 when there is none.
    key_labels: [table_schema, table_name]
    values: [seconds_since_last_run]
    query_ref: partman_status

  - metric_name: partman_errors_24h
    type: gauge
    help: part_log rows with status error in the last 24 hours.
    key_labels: [table_schema, table_name]
    values: [errors_24h]
    query_ref: partman_status

  - metric_name: partman_alerts_24h
    type: gauge
    help: part_log rows with status alert in the last 24 hours.
    key_labels: [table_schema, table_name]
    values: [alerts_24h]
    query_ref: partman_status

  - metric_name: partman_global_alerts_24h
    type: gauge
    help: part_log errors and alerts of the last 24 hours that belong to no table.
    values: [global_alerts_24h]
    query_ref: partman_global

queries:
  - query_name: partman_status
    query: |
      SELECT table_schema, table_name, `partitions`, partitions_left, premade, premake,
             COALESCE(pmax_rows_estimate, 0) AS pmax_rows_estimate,
             COALESCE(seconds_since_last_run, -1) AS seconds_since_last_run,
             errors_24h, alerts_24h
        FROM partman.status
  - query_name: partman_global
    query: |
      SELECT COUNT(*) AS global_alerts_24h
        FROM partman.part_log
       WHERE config_id IS NULL AND status IN ('error', 'alert') AND logged_at > NOW() - INTERVAL 1 DAY
```

## mysqld_exporter

The upstream `prometheus/mysqld_exporter` has no custom queries; run sql_exporter next to it. The
Percona build (`percona/mysqld_exporter`, shipped with PMM) reads custom query files
(`--collect.custom_query.mr` and the directory given by `--queries-file-name` in older versions).
The same query in that format:

```yaml
partman:
  query: |
    SELECT table_schema, table_name, `partitions`, partitions_left, premade, premake,
           COALESCE(pmax_rows_estimate, 0) AS pmax_rows_estimate,
           COALESCE(seconds_since_last_run, -1) AS seconds_since_last_run,
           errors_24h, alerts_24h
      FROM partman.status
  metrics:
    - table_schema:           {usage: "LABEL", description: "Schema"}
    - table_name:             {usage: "LABEL", description: "Table"}
    - partitions:             {usage: "GAUGE", description: "Partitions, pmax included"}
    - partitions_left:        {usage: "GAUGE", description: "Partitions left before 8192"}
    - premade:                {usage: "GAUGE", description: "Partitions after the current one"}
    - premake:                {usage: "GAUGE", description: "Configured premake"}
    - pmax_rows_estimate:     {usage: "GAUGE", description: "Estimated rows in pmax"}
    - seconds_since_last_run: {usage: "GAUGE", description: "Seconds since last maintenance, -1 for none"}
    - errors_24h:             {usage: "GAUGE", description: "Errors logged in 24 hours"}
    - alerts_24h:             {usage: "GAUGE", description: "Alerts logged in 24 hours"}
```

Metric names come out as `partman_<column>`, the same as the sql_exporter collector above.

## Alert rules

Prometheus rules for the metrics above. Thresholds assume the hourly event; scale them with the
schedule.

```yaml
groups:
  - name: mysql_partman
    rules:
      - alert: PartmanMaintenanceStale
        expr: partman_seconds_since_last_run > 3 * 3600 or partman_seconds_since_last_run < 0
        for: 15m
        labels: {severity: warning}
        annotations:
          summary: "partman has not maintained {{ $labels.table_schema }}.{{ $labels.table_name }}"
          description: "No successful run for 3 hours, or the last run failed. Check @@event_scheduler, the event status and partman.part_log."

      - alert: PartmanMaintenanceError
        expr: partman_errors_24h > 0
        labels: {severity: warning}
        annotations:
          summary: "partman errors on {{ $labels.table_schema }}.{{ $labels.table_name }}"

      - alert: PartmanAlert
        expr: partman_alerts_24h > 0
        labels: {severity: warning}
        annotations:
          summary: "partman alerts on {{ $labels.table_schema }}.{{ $labels.table_name }}"

      - alert: PartmanGlobalAlert
        expr: partman_global_alerts_24h > 0
        labels: {severity: warning}
        annotations:
          summary: "partman errors or alerts that belong to no table"
          description: "Check partman.part_log rows with config_id NULL."

      - alert: PartmanRowsInPmax
        expr: partman_pmax_rows_estimate > 0
        for: 30m
        labels: {severity: critical}
        annotations:
          summary: "rows in pmax of {{ $labels.table_schema }}.{{ $labels.table_name }}"
          description: "Maintenance is late or premake is too small. The next split copies these rows."

      - alert: PartmanNoPartitionsAhead
        expr: partman_premade == 0
        for: 10m
        labels: {severity: critical}
        annotations:
          summary: "no partition ahead of now on {{ $labels.table_schema }}.{{ $labels.table_name }}"

      - alert: PartmanPremakeBehind
        expr: partman_premade < partman_premake
        for: 3h
        labels: {severity: warning}
        annotations:
          summary: "fewer partitions ahead than premake on {{ $labels.table_schema }}.{{ $labels.table_name }}"

      - alert: PartmanPartitionLimit
        expr: partman_partitions_left < 500
        labels: {severity: warning}
        annotations:
          summary: "{{ $labels.table_schema }}.{{ $labels.table_name }} is near 8192 partitions"
          description: "Set a retention or a wider interval."
```

`PartmanPremakeBehind` does not apply to tables created with `infinite_time_partitions = 0` (they
premake from the newest row, not from now) or to id tables that are not being written; drop the rule
or filter those tables by label.

## Without Prometheus

A cron check that exits non-zero when something needs a look:

```bash
#!/usr/bin/env bash
set -euo pipefail
n=$(mysql --batch --skip-column-names -e "
  SELECT (SELECT COUNT(*) FROM partman.status
           WHERE maintenance_last_run IS NULL
              OR seconds_since_last_run > 10800
              OR errors_24h > 0
              OR alerts_24h > 0
              OR COALESCE(pmax_rows_estimate, 0) > 0
              OR premade = 0)
       + (SELECT COUNT(*) FROM partman.part_log
           WHERE config_id IS NULL AND status IN ('error', 'alert')
             AND logged_at > NOW() - INTERVAL 1 DAY)")
if [ "$n" -gt 0 ]; then
  echo "mysql_partman: $n table(s) or log row(s) need attention" >&2
  mysql --table -e "SELECT * FROM partman.status"
  mysql --table -e "SELECT logged_at, action, status, message FROM partman.part_log
    WHERE config_id IS NULL AND status IN ('error', 'alert') AND logged_at > NOW() - INTERVAL 1 DAY"
  exit 1
fi
```

Zabbix, Nagios and Datadog custom queries can use the same statement: one number, zero is healthy.
