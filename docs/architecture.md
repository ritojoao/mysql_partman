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
  tables/      part_config.sql, part_log.sql, part_settings.sql, part_async_queue.sql, part_throttle.sql
  functions/   one file per stored function (pure, no dynamic SQL)
  procedures/  one file per stored procedure
  views/       partitions.sql, status.sql
  events/      run_maintenance_event.sql, partition_data_async_event.sql (disabled)
  header.sql   CREATE DATABASE, USE, version table row
build.sh       concatenates the above into dist/mysql_partman--<version>.sql
dist/          generated install files (committed for each release)
updates/       mysql_partman--<from>--<to>.sql upgrade scripts
tests/         TAP suite, see testing.md
bin/           create_definer.sql (least-privilege definer), dump_partition.sh (archive export), throttle_on_replica_lag.sh (replica lag watcher for the throttle flag)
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
  `SYSTEM_VARIABLES_ADMIN`. With the binary log on and no SUPER, creating a stored
  function still fails with error 1419 unless `log_bin_trust_function_creators = 1`
  (a parameter group setting on RDS and Aurora).
- Build order: header, tables, functions, procedures (internal first, alphabetical),
  views, events.

## Install, upgrade, version

- Install: `mysql < dist/mysql_partman--<version>.sql`. Idempotent: tables are
  kept, routines and views are replaced, and the event is created only if it does not
  exist (`CREATE EVENT IF NOT EXISTS`), so a changed schedule or status is kept.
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
  `range_unix_timestamp`, `range_int_epoch`, `range_to_days`, `range_to_seconds`,
  `range_year`, `range_columns_uuid7`, `list_columns`), `partition_interval`, `epoch`,
  `offset_id`, `date_trunc_interval`, `has_pmax`, `time_zone` (TIMESTAMP tables).
- Premake: `premake`, `infinite_time_partitions`, `max_partitions_per_run`,
  `pmax_repair_max_rows`.
- Retention: `retention`, `retention_keep_table`, `retention_keep_index`,
  `retention_schema`.
- Scheduling: `automatic_maintenance`, `maintenance_order`, `maintenance_last_run`,
  `analyze_new_partition`.
- Locking: `lock_wait_timeout`, `lock_retries`, `lock_retry_sleep`,
  `long_trx_threshold`.
- State: `undo_in_progress`, `partition_data_in_progress`, `partition_data_position`
  (JSON, where `partition_data_proc` resumes).

Sub-partitioning is planned (M6) and is not in the code yet: there are no `sub_partition_*`
columns. Unlike pg_partman there will be no `part_config_sub`: MySQL has a single
sub-partitioning level and its subpartitions need no maintenance of their own.

### part_settings

Global key/value defaults, the counterpart of the `pg_partman_bgw.*` GUCs.

| name | default | meaning |
|---|---|---|
| `maintenance_wait` | `0` | seconds to sleep between tables in `run_maintenance()`; a larger value counts as 3600 |
| `analyze` | `off` | `on` = analyze the partition that has just stopped being current (`ALTER TABLE ... ANALYZE PARTITION`) after maintenance creates partitions; `part_config.analyze_new_partition` and the `p_analyze` argument override it |
| `skip_read_only` | `on` | do nothing when the server is read-only |
| `log_retention_days` | `90` | `part_log` rows older than this are purged by maintenance, at most 10000 rows per call; whole number 0 to 36500 (0 keeps all), a larger value counts as 36500, anything else counts as 0 and logs an `alert` row |
| `default_premake` | `4` | used when `premake` is NULL at creation; at most 8000, a negative or non-numeric value counts as 4 |
| `test_hooks` | `off` | `on` = `_load_check` honours the `@partman_test_*` session variables (tests only); read by `_test_hooks_on()` |
| `schema_lock_wait` | `60` | seconds `run_maintenance_schema` waits for another run's lock before it logs `skip`; `0` = skip at once; capped at `3600` |

The event interval is changed with `ALTER EVENT partman.run_maintenance_event ON SCHEDULE ...`.

### part_throttle

The external throttle flag (0.9.0): at most one row, `id` 1, with `reason`, `set_at`, `expires_at` (UTC; NULL = no
expiry) and `set_by`. `throttle_set` writes it, `throttle_clear` deletes it, and `_load_check` reads it through
`_throttle_reason()` before every batch of `partition_data_proc` and `undo_partition_proc`. An expired row counts as off.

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
| hour, minute and second multiples | `pYYYYMMDD_HHMISS` | `p20261110_130000` |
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
For the function-based methods the bound is the integer the function returns (for
`range_columns_uuid7` the bound is a UUID literal built from a timestamp);
internal helpers `_bound_to_time` / `_time_to_bound` convert in both directions per
method, so the planner works in DATETIME (or BIGINT for id) regardless of method.
`_decode_bounds` calls `_bound_to_time` once per partition into the session table `_partition_decoded`;
`_bounds`, `_retention_apply` and `_maintain_core` read that table.
Procedures convert one instant or one row value through `_encode_time` and `_decode_value`, which wrap
`_time_to_bound` and `_value_to_time` for the table's configuration id. For method `range_columns_custom` they call
the user functions in `part_config.time_encoder` and `time_decoder` by name through dynamic SQL (`_encode_time_by`,
`_decode_value_by`, which also serve `_create_partition` before the configuration row exists). `_decode_bounds` then
decodes the bounds in one ordered cursor pass instead of with `_bound_to_time`. `_check_time_codec` validates a pair of functions at
create time and `_check_custom_bounds` checks the bounds of an adopted table. The views cannot call a user function, so
`partitions` shows the stored bounds and `status.premade` is NULL for such a table.

Time boundaries are truncated like pg_partman does: year multiples to the year,
month multiples to the month, week to Monday, day to midnight, hour, minute and second to
the multiple of the interval since midnight, unless `date_trunc_interval` says
otherwise. TIMESTAMP tables store UTC instants, so their math runs in the zone saved in
`part_config.time_zone`: `_maintain_one` switches the session to it and back.
Epoch and UUIDv7 tables always use UTC. `DATE` and `DATETIME` tables use the session
time zone of the caller (the event uses the zone stored with it). See best_practices.md.

### The catch-all partition

`pmax VALUES LESS THAN (MAXVALUE)` is always last. It exists so that inserts never
fail with error 1526 when maintenance has fallen behind. The design keeps it empty:

- `REORGANIZE PARTITION pmax INTO (new..., pmax)` on an empty `pmax` only changes
  metadata. This is the normal premake path.
- If rows are found in `pmax`, maintenance logs an `alert`. If their number is at
  most `pmax_repair_max_rows`, it creates the partitions that cover them in the
  same REORGANIZE (a short blocking copy of those rows). Above the threshold it
  does nothing but alert, and the DBA runs `partition_data_proc` in a window. With a
  NULL source it reads the rows from `pmax`, creates the partitions that cover them
  and moves the rows in batches, then clears `partition_data_in_progress`. While it
  has not finished, maintenance skips the table.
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
   `run_maintenance_proc` does the same; `run_maintenance_table` of one table does not (with `p_table` NULL it
   purges like `run_maintenance()`).

`_maintain_one(config_id, analyze, dry_run)`:

1. Skip when `undo_in_progress` or `partition_data_in_progress` (one `skipped` row,
   `maintenance_last_run` untouched). Otherwise `_tz_enter`, then the steps below
   (`_maintain_core`), then `_tz_leave`, also when the table fails.
2. Read the layout from `information_schema.PARTITIONS`; check that the last
   partition is `pmax VALUES LESS THAN (MAXVALUE)`, after at least one other (with
   `has_pmax = 0`: that there is no `MAXVALUE` partition). A mismatch is an `error`,
   no DDL. The partition method and expression are not compared with `part_config`.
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
   loop goes on, as it does after any failed statement (the run is marked failed);
   one holding rows next to an empty partition (interrupted after `EXCHANGE`) only
   needs the `DROP PARTITION`, and its indexes are dropped when the keep-index setting asks. Otherwise a single `DROP PARTITION p1, p2, ...`. ADD and DROP are
   never in one statement.
8. Set `maintenance_last_run`. On error it is set to NULL, which monitoring picks up.

Every DDL goes through `_exec`, which applies `lock_wait_timeout`, retries on
errors 1205 and 1213 up to `lock_retries` times (at most 100) sleeping `lock_retry_sleep` (at most 3600 s), and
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
| retention, keep | `CREATE TABLE LIKE`, `REMOVE PARTITIONING` (empty), `EXCHANGE PARTITION`, `DROP PARTITION` | metadata; EXCHANGE validates only the rows of the table swapped in (the archive table, created empty, so it is fast); the partition's rows are not scanned. `WITHOUT VALIDATION` is not used |
| `pmax` repair, gap fill | `REORGANIZE` of a non-empty partition | copies rows, blocks writes; guarded by thresholds |
| offline partitioning, undo | `PARTITION BY`, `REMOVE PARTITIONING` | full table copy; explicit only |

mysql_partman never issues a full-copy statement from scheduled maintenance.

## Data movement

0.6.0 adds these procedures. All of them log with `part_log` actions `partition_data`,
`undo` or `gap_fill`, and all keep a flag in `part_config` that makes maintenance skip
the table until the work ends.

- `partition_data_proc(table, source_table, options)` copies rows into a managed table
  in primary-key order, one batch per transaction, sleeping between batches. With a NULL
  source it moves the rows out of `pmax`. It records `partition_data_position` and
  `partition_data_in_progress`, so a stopped run continues where it ended. It is the
  building block for partitioning an existing table with `allow_copy` or with a
  `<table>_new` copy and a rename swap.
- `undo_partition(table, keep_config)` removes the partitioning of a table (a full table
  copy). `undo_partition_proc(table, target_table, options)` copies the rows into a plain
  target table in batches instead, and sets `undo_in_progress`.
- `partition_gap_fill(table, dry_run)` splits partitions wider than the interval with
  `REORGANIZE PARTITION`.

For very large or very hot tables the howto recommends gh-ost, pt-online-schema-change
or spirit and shows how to get the target `PARTITION BY` clause from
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

Routines are `SQL SECURITY DEFINER`. `bin/create_definer.sql` creates a definer with
the grants below; it also has a per-schema variant, commented out. Install with
`build.sh --definer` or as that user.

- On `partman.*`: `SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, CREATE ROUTINE,
  ALTER ROUTINE, EXECUTE, EVENT, CREATE VIEW, CREATE TEMPORARY TABLES`.
- On `*.*`, so that it can maintain any managed schema and any archive schema:
  `SELECT, INSERT, DELETE, ALTER, CREATE, DROP, INDEX, TRIGGER`.
- `PROCESS` (for `INNODB_TRX` and `INNODB_TABLES`), and `SELECT` on
  `performance_schema.metadata_locks` and `performance_schema.threads`, for the lock
  pre-check. Without them the check is silent and the table is maintained.

With the binary log on and no SUPER the install fails with error 1419 unless
`log_bin_trust_function_creators = 1`.

`EXECUTE` on the routines is administrator access, because they run with the rights of the definer. Do not grant it
to application accounts. The views `partitions` and `status`
read `information_schema` as the caller, and MySQL shows the
partitions of a table only to an account with a privilege on it. A caller without one
sees no `partitions` rows, and `status` shows `partitions` and `premade` as 0.

The views are `SQL SECURITY DEFINER`, so `status` reads `part_config` and `part_log` for any account that may select
from it. That account learns the schema and name of every managed table, its last maintenance run and its error
and alert counts, even with no privilege on the table. It does not learn partition names, bounds or row estimates
(those come from `information_schema`, filtered by the caller). The views are left as they are: grant `SELECT`
on `partitions` and `status` to operators only, not to application accounts. A caller with only these grants
cannot call any routine (`tests/shell/test-view-privileges.sh`).

## Compatibility

- MySQL 8.0.19+ (8.0.39 is the oldest tested), 8.4 LTS, current innovation/LTS.
- `_server_flavor()` tells MariaDB from MySQL and `_server_version()` returns the version as an integer. The code
  otherwise uses features that exist on all supported releases, and the instant-column check only runs on 8.0.29 and
  later.
- MariaDB 10.11 and 11.4 are supported with the same install file; see [mariadb.md](mariadb.md).

## Error handling conventions

- Invalid input and unsupported layouts raise `SQLSTATE '45000'` with a message
  starting `partman: `, before any DDL.
- Failures during maintenance never raise to the caller; they are logged as
  `error` and the run continues with the next table.
- Conditions that need a human are logged as `alert`.
- Conditions that are fine (empty table, nothing to do) log nothing.
