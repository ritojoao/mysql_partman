# Architecture

How mysql_partman is put together, and why. Read [scope.md](scope.md) first for
what it does; [mysql_partman.md](mysql_partman.md) is the object reference.

## Overview

```
              +---------------------------- schema partman ----------------------------+
 cron  ---->  | run_maintenance()  <----  run_maintenance_event (EVERY 1 HOUR)         |
 DBA   ---->  | create_parent() / create_partition() / show_*() / partition_data_proc()|
              |        |                                                               |
              |        v                                                               |
              |  part_config (one row per managed table)     part_settings (globals)   |
              |        |                                                               |
              |        v                                                               |
              |  _maintain_one  ->  _plan_*  ->  _exec  ->  part_log                    |
              +--------|---------------------------------------------------------------+
                       v
        ALTER TABLE app.events REORGANIZE PARTITION pmax INTO (...)
        ALTER TABLE app.events EXCHANGE PARTITION p20260801 WITH TABLE archive.events_p20260801
        ALTER TABLE app.events DROP PARTITION p20260801
```

Everything is SQL inside one schema, `partman`. There is no client program, no
plugin and no daemon. The only things that must exist outside are a scheduler
(the server's event scheduler, or any cron that can run `CALL partman.run_maintenance()`).

## Source layout

```
sql/
  tables/      part_config.sql, part_log.sql, part_settings.sql
  functions/   one file per stored function (pure, no dynamic SQL)
  procedures/  one file per stored procedure
  views/       partitions.sql, status.sql
  events/      run_maintenance_event.sql
  header.sql   CREATE DATABASE, USE, version table row
build.sh       concatenates the above into dist/mysql_partman--<version>.sql
dist/          generated install files (committed for each release)
updates/       mysql_partman--<from>--<to>.sql upgrade scripts
tests/         TAP suite, see testing.md
bin/           optional shell tools (dump_partition.sh)
docs/
VERSION        single source of the version string
```

Rules for source files:

- One object per file, file named after the object. Files start with
  `DROP ... IF EXISTS` for routines and views, `CREATE TABLE IF NOT EXISTS` for tables.
- Routine bodies use `DELIMITER $$`.
- Names starting with `_` are internal and may change in any release.
- No `DEFINER` clause in source. `build.sh --definer 'user@host'` injects one;
  without it the installing user becomes the definer.
- No `SET GLOBAL`, no `SET sql_log_bin`, nothing that needs SUPER or
  `SYSTEM_VARIABLES_ADMIN`, so the file installs on RDS/Aurora and Cloud SQL.
- Build order: header, tables, functions, procedures (internal first, alphabetical),
  views, events.

## Install, upgrade, version

- Install: `mysql < dist/mysql_partman--<version>.sql`. Idempotent: tables are
  kept, routines, views and the event definition are replaced.
- `SELECT partman.version();` returns the installed version.
- Upgrade: the same install file is also the upgrade for routines. Table changes
  live in `updates/mysql_partman--<from>--<to>.sql`, applied in order before the
  new install file. The install file refuses to run when `part_config` has an
  older layout than it expects and names the update script to apply.
- Uninstall: `DROP DATABASE partman;`. Managed tables keep their partitions.

## Configuration tables

### part_config

One row per managed table. Columns are grouped; the full list with types and
defaults is in the reference.

- Identity: `table_schema`, `table_name`, `control_column`, `control_type`.
- Layout: `partition_type` (`time`, `id`), `partition_method` (`range_columns`,
  `range_unix_timestamp`, `range_to_days`, `range_to_seconds`, `range_year`,
  `list_columns`), `partition_interval`, `epoch`, `offset_id`,
  `date_trunc_interval`, `datetime_string`, `has_pmax`.
- Sub-partitioning: `sub_partition_method`, `sub_partition_expr`, `sub_partitions`.
- Premake: `premake`, `infinite_time_partitions`, `max_partitions_per_run`,
  `pmax_repair_max_rows`.
- Retention: `retention`, `retention_keep_table`, `retention_keep_index`,
  `retention_schema`.
- Scheduling: `automatic_maintenance`, `maintenance_order`, `maintenance_last_run`,
  `analyze_new_partition`.
- Locking: `lock_wait_timeout`, `lock_retries`, `lock_retry_sleep`,
  `long_trx_threshold`.
- State: `undo_in_progress`, `partition_data_in_progress`.

Unlike pg_partman there is no `part_config_sub`: MySQL has a single
sub-partitioning level and its subpartitions need no maintenance of their own.

### part_settings

Global key/value defaults, the counterpart of the `pg_partman_bgw.*` GUCs.

| name | default | meaning |
|---|---|---|
| `maintenance_wait` | `0` | seconds to sleep between tables in `run_maintenance()` |
| `analyze` | `off` | default for analyzing the newly current partition |
| `skip_read_only` | `on` | do nothing when the server is read-only |
| `log_retention_days` | `90` | `part_log` rows older than this are purged by maintenance |
| `default_premake` | `4` | used when `premake` is NULL at creation |

The event interval is changed with `ALTER EVENT partman.run_maintenance_event ON SCHEDULE ...`.

### part_log

Append-only record of every statement run (or planned, in a dry run), every retry,
error, alert and skipped run. It is the pg_jobmon replacement. `run_id` groups the
rows of one maintenance call.

## Partition layout

### Names

Partition names are derived from the **lower bound** of the partition:

| interval | name | example |
|---|---|---|
| year multiples | `pYYYY` | `p2026` |
| month multiples | `pYYYYMM` | `p202611` |
| day and week multiples | `pYYYYMMDD` | `p20261110` |
| hour and minute multiples | `pYYYYMMDD_HHMISS` | `p20261110_130000` |
| id | `p<lower bound>` | `p3000000` |
| catch-all | `pmax` | |

The name is a label only. Maintenance never parses names: boundaries always come
from `information_schema.PARTITIONS.PARTITION_DESCRIPTION`, so adopted tables with
any naming scheme work.

Archive tables created by retention are named `<table>_<partition>`, truncated on
the table part so the result fits 64 characters and keeps the suffix: the form is
`<table prefix>_<first 8 hex of SHA2('schema.table', 256)>_<partition>`, deterministic, so
long names sharing a prefix stay distinct and a rerun finds its own archive.

### Boundaries

For `range_columns` and `list_columns` the bound is a literal of the column type.
For the function-based methods the bound is the integer the function returns;
internal helpers `_bound_to_time` / `_time_to_bound` convert in both directions per
method, so the planner works in DATETIME (or BIGINT for id) regardless of method.

Time boundaries are truncated like pg_partman does: year multiples to the year,
month multiples to the month, week to Monday, day to midnight, hour and minute to
the multiple of the interval since midnight, unless `date_trunc_interval` says
otherwise. All time math uses the session time zone of the maintenance connection;
TIMESTAMP tables store UTC instants, so run maintenance with a fixed `time_zone`
(the event uses the server default). See best_practices.md.

### The catch-all partition

`pmax VALUES LESS THAN (MAXVALUE)` is always last. It exists so that inserts never
fail with error 1526 when maintenance has fallen behind. The design keeps it empty:

- `REORGANIZE PARTITION pmax INTO (new..., pmax)` on an empty `pmax` only changes
  metadata. This is the normal premake path.
- If rows are found in `pmax`, maintenance logs an `alert`. If their number is at
  most `pmax_repair_max_rows`, it creates the partitions that cover them in the
  same REORGANIZE (a short blocking copy of those rows). Above the threshold it
  does nothing but alert, and the DBA runs `partition_data_proc` in a window.
- `max_partitions_per_run` stops a single far-future row from creating thousands
  of partitions.

Tables created with `pmax => false` have no catch-all; new partitions are added
with `ADD PARTITION` and out-of-range inserts fail. That is the strict mode.

## Maintenance algorithm

`run_maintenance()`:

1. Return immediately if the server is `read_only`, `super_read_only` or `innodb_read_only`, or a Group Replication member that is not PRIMARY, and
   `skip_read_only` is on (one `skipped` row), or if another run holds
   `GET_LOCK('partman.maintenance')` (one `skip` row).
2. For each `part_config` row with `automatic_maintenance = 1`, ordered by
   `maintenance_order` (NULLs last) then name, call `_maintain_one` inside an
   error handler, so one broken table never stops the rest. Sleep
   `maintenance_wait` between tables.
3. Purge `part_log` rows older than `log_retention_days` (0 = keep all): one
   `DELETE ... LIMIT 10000`, never in a dry run, silent if it fails.
   `run_maintenance_proc` does the same; `run_maintenance_table` does not.

`_maintain_one(config_id, analyze, dry_run)`:

1. Skip when `undo_in_progress` or `partition_data_in_progress`.
2. Read the layout from `information_schema.PARTITIONS`; verify it still matches
   the config (method, expression, catch-all). A mismatch is an `error`, no DDL.
3. Pre-check locks: if a transaction older than `long_trx_threshold` holds a
   metadata lock on the table (`performance_schema.metadata_locks` joined with
   `threads` and `information_schema.INNODB_TRX`), log `skipped` with the
   processlist id and the age, and return without touching `maintenance_last_run`.
   The ALTER would queue behind it and stall every new query. Threshold 0 disables
   the check; if the check itself fails (no `performance_schema`, no privilege) it
   is silent and the table is maintained.
4. Count the rows in `pmax`, bounded by `LIMIT pmax_repair_max_rows + 1`. Above the
   limit: `alert`, no reorganize, no new partitions (retention still runs).
5. Premake. Target upper bound:
   - time, `infinite_time_partitions = 1`: start of the current period + (`premake` + 1) intervals.
   - time, `infinite_time_partitions = 0`: same, from the period of `MAX(control)`; nothing when the table is empty.
   - id: from the interval that holds `MAX(control)`.
   Build the missing partitions from the current last bound to the target, capped
   by `max_partitions_per_run` and the 8192 limit, and run one REORGANIZE (or ADD).
6. If this run created partitions and analyze is on (argument, else
   `analyze_new_partition`, else setting `analyze`), `ALTER TABLE ... ANALYZE PARTITION`
   the partition before the one holding `NOW()` (or `MAX(control)` for id), logged
   as action `analyze`.
7. Retention. Partitions whose upper bound is at or below the cutoff
   (`NOW() - retention`, or `MAX(control) - retention` for id), never the newest
   one before `pmax`. With `retention_keep_table = 1`, first the instant-column
   guard: if `INNODB_TABLES.TOTAL_ROW_VERSIONS` is above 0 (MySQL refuses EXCHANGE),
   an `alert` is logged and retention is skipped. Then per partition:
   `CREATE TABLE archive LIKE parent`, `REMOVE PARTITIONING`, `EXCHANGE`,
   `DROP PARTITION`, and with `retention_keep_index = 0` the archive's secondary
   indexes are dropped. An existing archive is reused when empty; one holding rows
   next to a partition that also has rows is an `error` for that partition and the
   loop goes on. Otherwise a single `DROP PARTITION p1, p2, ...`. ADD and DROP are
   never in one statement.
8. Set `maintenance_last_run`. On error it is set to NULL, which monitoring picks up.

Every DDL goes through `_exec`, which applies `lock_wait_timeout`, retries on
errors 1205 and 1213 up to `lock_retries` times sleeping `lock_retry_sleep`, and
logs each attempt. In a dry run `_exec` logs the statement with status `dry_run`
and runs nothing; the planner continues as if it had succeeded, so the log is the
complete plan.

Maintenance is re-entrant. All DDL in MySQL commits implicitly and cannot be
rolled back, so each step is safe to repeat: an interrupted archive (table created
but partition not exchanged) is detected and resumed on the next run.

## Which DDL is used, and what it costs

| Operation | Statement | Cost in InnoDB (8.0/8.4) |
|---|---|---|
| premake | `REORGANIZE PARTITION pmax INTO (...)` with `pmax` empty | metadata only; brief exclusive metadata lock |
| premake, no catch-all | `ADD PARTITION` | metadata only |
| retention, drop | `DROP PARTITION` | metadata plus file unlink |
| retention, keep | `CREATE TABLE LIKE`, `REMOVE PARTITIONING` (empty), `EXCHANGE PARTITION`, `DROP PARTITION` | metadata; EXCHANGE validates rows unless `WITHOUT VALIDATION`, which is used here because the archive table is empty |
| `pmax` repair, gap fill | `REORGANIZE` of a non-empty partition | copies rows, blocks writes; guarded by thresholds |
| offline partitioning, undo | `PARTITION BY`, `REMOVE PARTITIONING` | full table copy; explicit only |

mysql_partman never issues a full-copy statement from scheduled maintenance.

## Data movement

`partition_data_proc` copies rows from a source table into a managed table in
primary-key order, one batch per transaction, sleeping between batches, logging
its position so that it can resume. It optionally deletes from the source. This
is the building block for partitioning an existing table online (build
`<table>_new`, copy, rename swap) and for `undo_partition_proc`. For very large or
very hot tables the howto recommends gh-ost, pt-online-schema-change or spirit and
shows how to get the target `PARTITION BY` clause from
`dump_partitioned_table_definition`.

## Replication and managed services

- DDL replicates as statements. Maintenance must run on the primary only. Events
  are created disabled on replicas (`REPLICA_SIDE_DISABLED`), and the read-only
  check makes a cron-driven call harmless on a replica. After a failover the event
  must be enabled on the new primary; the howto covers it.
- Group Replication / InnoDB Cluster: run on the primary; the read-only check
  covers secondaries in single-primary mode.
- `part_log` and `part_config` writes replicate like any table.
- RDS/Aurora: install as the master user; set `event_scheduler=ON` in the
  parameter group, or call `run_maintenance()` from an external scheduler.

## Privileges

Routines are `SQL SECURITY DEFINER`. The definer needs, on managed schemas:
`SELECT, INSERT, DELETE, ALTER, CREATE, DROP`; on archive schemas: `CREATE, ALTER,
DROP, INSERT`; `SELECT` on `performance_schema.metadata_locks` and `threads`, plus `PROCESS`
(for `INNODB_TRX`), for the lock pre-check (optional: without them it is silent
and skipped); `EVENT` on `partman`. Callers only need `EXECUTE` on the
routines they use. M7 ships a script that creates such a definer.

## Compatibility

- MySQL 8.0.19+ (8.0.39 is the oldest tested), 8.4 LTS, current innovation/LTS.
- Feature differences are handled at runtime by checking `VERSION()` in one
  helper, `_server_flavor()`, never by separate source trees.
- MariaDB is a milestone of its own (M8).

## Error handling conventions

- Invalid input and unsupported layouts raise `SQLSTATE '45000'` with a message
  starting `partman: `, before any DDL.
- Failures during maintenance never raise to the caller; they are logged as
  `error` and the run continues with the next table.
- Conditions that need a human are logged as `alert`.
- Conditions that are fine (empty table, nothing to do) log nothing.
