# Quickstart

From install to the first managed table in about five minutes. Every command here is copied from the [README](../README.md) or the [reference](mysql_partman.md).

## 1. Requirements

- MySQL 8.0 or 8.4, or MariaDB 10.11 or 11.4 (experimental until 1.0.0; CI runs the suite on both, see [mariadb.md](mariadb.md) for the known differences).
- An account that can create the `partman` schema (the install file creates it) and can create tables in your schema.
- The event scheduler ON. Check it:

```sql
SELECT @@event_scheduler;
```

  It is ON by default since MySQL 8.0, but OFF in the default RDS and Aurora parameter groups; there it is set in the parameter group. The MariaDB image starts with it OFF.

- With the binary log on, an account without `SUPER` needs `log_bin_trust_function_creators = 1` before the install, or the install fails with error 1419.

## 2. Install

The install file is committed as `dist/mysql_partman--1.2.0.sql`. Only developers need to rebuild it, with `./build.sh`. Load it with:

```bash
mysql -u root -p < dist/mysql_partman--1.2.0.sql
```

This creates the `partman` schema with `part_config`, `part_log`, `part_settings`, `part_async_queue`, the routines, two views and two events (an hourly one, and `partition_data_async_event`, disabled). Running it again keeps the tables and the event and replaces the routines and views. To remove everything, `DROP DATABASE partman;`.

Upgrading from an older version needs the update files first; see [upgrading.md](upgrading.md).

## 3. Make a table

Create a schema and a table with a `DATETIME` column and a primary key that includes it:

```sql
CREATE DATABASE IF NOT EXISTS app;

CREATE TABLE app.events (
  id         BIGINT NOT NULL AUTO_INCREMENT,
  created_at DATETIME NOT NULL,
  payload    JSON,
  PRIMARY KEY (id, created_at)
);

CALL partman.create_partition('app.events', 'created_at', '1 day', '{"premake": 4}');
```

The arguments are the table (schema-qualified), the control column, the interval and a JSON object of options. `premake` is the number of partitions kept ahead of the current one. The call adds the current day, four days ahead and a `pmax` catch-all partition.

A table that already has rows needs `allow_copy`, or the steps in [migrate_to_partman.md](migrate_to_partman.md).

## 4. Look at it

```sql
CALL partman.show_partitions('app.events', 'DESC');
SELECT table_name, premade, premake, last_status, errors_24h FROM partman.status;
```

`show_partitions` returns one row per partition, `pmax` included, with its bounds, row counts and sizes. `is_current` marks the partition that holds `NOW()`.

`partman.status` returns one row per managed table. `premade` is the number of partitions ahead of the current one, to compare with `premake`.

## 5. Maintenance

The event `partman.run_maintenance_event` runs every hour and calls `run_maintenance()`, which adds partitions and applies retention. To run it by hand:

```sql
CALL partman.run_maintenance();
```

For hourly partitions, run the event every 10 or 15 minutes instead (`ALTER EVENT`, see the [reference](mysql_partman.md#scheduling)).

## 6. Retention

Set `retention` on the table's row in `part_config`. Every partition whose upper bound is older than the retention is archived, because `retention_keep_table` defaults to 1:

```sql
UPDATE partman.part_config SET retention = '90 day' WHERE table_schema = 'app' AND table_name = 'events';
```

The archive tables are named `<table>_<partition>` in the table's own schema, unless `retention_schema` is set. See [Retention](mysql_partman.md#retention) in the reference.

## 7. Undo

To return the table to a plain, unpartitioned table, keeping all rows:

```sql
CALL partman.undo_partition('app.events', 0);
```

This is one blocking table copy. The table is removed from `part_config` unless the second argument is 1. See [undo_partition](mysql_partman.md#undo_partition) in the reference.

## 8. Next steps

- [mysql_partman.md](mysql_partman.md): reference for every object.
- [mysql_partman_howto.md](mysql_partman_howto.md): worked examples.
- [migrate_to_partman.md](migrate_to_partman.md): partitioning a table that already has data, and the way back.
- [best_practices.md](best_practices.md): MySQL partitioning practices behind the design.
- [faq.md](faq.md): short answers.
