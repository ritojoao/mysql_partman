# API stability

mysql_partman is installed into the schema `partman`. This page says which parts of that schema are the public API,
which are internal, and how each may change. `tests/test-api-surface.sql` checks the public surface listed here.

## Public

- Routines in `partman` whose name does not start with an underscore: their names, the names and the order of
  their parameters, and the parameter modes (`IN`, `OUT`). Data types and lengths are not part of the check.
- The option keys accepted in the JSON `p_options` arguments (`create_partition`, `drop_partition`, `partition_data_proc`,
  `partition_data_async`, `undo_partition_proc`, `maintenance_event_definition`, and from 1.1.0 `export_partition`, `record_export`, `restore_partition`, `convert_verify`, `convert_cutover`) and their meaning, as documented in [mysql_partman.md](mysql_partman.md).
- The views `partman.partitions` and `partman.status` and their columns, in order.
- The columns of the tables `partman.part_config`, `partman.part_log`, `partman.part_settings`, `partman.part_async_queue`, `partman.part_throttle` and (from 1.1.0) `partman.part_export`, in order, and
  the setting names in `part_settings`.
- The columns of the result sets and of `partman.partman_result` that the routines document.
- The prefix `partman: ` of every error message raised by the routines.

## Internal

- Routines whose name starts with an underscore. Their number, names and parameters may change in any release.
- Staging and archive tables the routines create, and the temporary tables other than `partman_result`.
- The wording of messages in `part_log` and of text after the `partman: ` prefix. Match the prefix, not the rest.
- The `partman.run_maintenance_event` and `partman.partition_data_async_event` event definitions other than their names
  (the second is created disabled).

## Rules

Before 1.0.0, a public change may land in a minor release. Every such change is listed in
[CHANGELOG.md](../CHANGELOG.md) and is covered by an update script in `updates/`.

From 1.0.0, a public change that removes or renames an object, changes the name, mode or order of a parameter, or
removes or reorders a column happens only in a major release. New routines, new optional keys, new views and new
trailing columns can come in a minor release. `tests/test-api-surface.sql` guards this: it fails when the public
surface differs from its snapshot. An intended change updates the test in the same commit.

## Public routines

Parameters are listed as `MODE name` in declaration order. The list is the one asserted by the test.

| Routine | Parameters | Purpose |
| --- | --- | --- |
| `check_default` | `IN p_exact_count` | Managed tables that have rows in pmax. |
| `check_unique` | `IN p_table` | Every PRIMARY and UNIQUE key of a managed table and what partitioning means for it. |
| `config_cleanup` | `IN p_table` | Stop managing a table: delete its `part_config` row, leave the table and its data. |
| `convert_cutover` | `IN p_table, IN p_new, IN p_options` | *1.1.0.* Day D of a table conversion: swap the plain table and its partitioned copy with one `RENAME TABLE`, copy the tail, verify, rename the `part_config` row; `rollback` undoes it. |
| `convert_verify` | `IN p_source, IN p_new, IN p_options` | *1.1.0.* Compare a plain table with its partitioned copy: row count and checksum. Reads only. |
| `create_parent` | `IN p_table, IN p_column, IN p_type, IN p_interval, IN p_premake` | Put a table under management (short form of `create_partition`). |
| `create_partition` | `IN p_table, IN p_control, IN p_interval, IN p_options` | Put a table under management, with options. |
| `create_partition_id` | `IN p_table, IN p_until` | Create every partition of an id table up to the one that holds a value. |
| `create_partition_time` | `IN p_table, IN p_until` | Create every partition of a time table up to the one that holds a timestamp. |
| `drop_partition` | `IN p_table, IN p_options` | Apply retention once to a time or id table, with options (`keep_index`, `reference_timestamp`, ...). |
| `drop_partition_id` | `IN p_table, IN p_retention, IN p_keep_table, IN p_retention_schema, IN p_dry_run` | Apply retention once to an id table, without changing `part_config`. |
| `drop_partition_time` | `IN p_table, IN p_retention, IN p_keep_table, IN p_retention_schema, IN p_dry_run` | Apply retention once to a time table, without changing `part_config`. |
| `dump_partitioned_table_definition` | `IN p_table` | Print the statements that recreate the partitioning of a managed table elsewhere. |
| `export_partition` | `IN p_table, IN p_partition, IN p_options` | *1.1.0.* Export one partition to the cold tier (S3 on Aurora MySQL, a file elsewhere) and write the manifest. Drops nothing. |
| `export_pending` | `IN p_table` | *1.1.0.* Export every archive table of one managed table, or of all with `export_target`, that has no verified manifest row. |
| `maintenance_event_definition` | `IN p_options` | Return the `CREATE EVENT` statement for a maintenance event, for one schema or all tables (the statement is not executed). |
| `partition_data_async` | `IN p_table, IN p_options` | Queue a drain of pmax for a background job (event `partition_data_async_event` or `partition_data_async_run`). |
| `partition_data_async_cancel` | `IN p_job_id` | Cancel a pending or running async job. |
| `partition_data_async_run` | (none) | Work off the async queue once, in the caller's session. |
| `partition_data_proc` | `IN p_table, IN p_source_table, IN p_options` | Move rows into a managed table in batches, one transaction per batch. |
| `partition_gap_fill` | `IN p_table, IN p_dry_run` | Split partitions that span more than one interval into interval-sized partitions. |
| `record_export` | `IN p_table, IN p_partition, IN p_options` | *1.1.0.* Register an export made outside the server (`bin/export_parquet.sh`) in the manifest, after comparing the row count. |
| `restore_partition` | `IN p_table, IN p_partition, IN p_options` | *1.1.0.* Bring a cold partition back as an archive table: load the verified export, compare the count with the manifest (on MySQL a second call with `{"verify": true}` after the client ran the `LOAD DATA`). |
| `run_analyze` | `IN p_table` | `ANALYZE TABLE` on one managed table, or on all of them when NULL. |
| `run_maintenance` | (none) | Maintain every table with `automatic_maintenance = 1`. |
| `run_maintenance_proc` | `IN p_wait, IN p_analyze` | Same work as `run_maintenance()`, with the wait and analyze arguments. |
| `run_maintenance_schema` | `IN p_schema` | Same work as `run_maintenance()`, for the tables of one schema. |
| `run_maintenance_table` | `IN p_table, IN p_analyze, IN p_dry_run` | Maintain one table, or every automatic table when NULL. |
| `show_partition_info` | `IN p_table, IN p_partition` | The `show_partitions` row for one partition. |
| `show_partition_name` | `IN p_table, IN p_value` | The partition that holds a value, or that would hold it by the naming rule. |
| `show_partitions` | `IN p_table, IN p_order` | One row per partition of a managed table, pmax included. |
| `throttle_clear` | (none) | Turn the external throttle flag off. Does nothing when it is off. |
| `throttle_set` | `IN p_reason, IN p_seconds` | Turn the external throttle flag on, or replace its reason and expiry. NULL seconds keeps it on until `throttle_clear`. |
| `throttle_status` | (none) | One line: `off`, `off (expired: <reason>)`, `on: <reason>` or `on: <reason>, until <time> UTC`. |
| `undo_partition` | `IN p_table, IN p_keep_config` | Take the partitioning off a managed table in one blocking copy. |
| `undo_partition_proc` | `IN p_table, IN p_target_table, IN p_options` | Take the partitioning off a managed table in batches. |
| `version` | (none) | Installed version. |

## Public views

| View | Columns |
| --- | --- |
| `partitions` | `table_schema`, `table_name`, `position`, `partition_name`, `lower_bound`, `upper_bound`, `table_rows`, `data_bytes`, `index_bytes`, `is_pmax` |
| `status` | `table_schema`, `table_name`, `partitions`, `premade`, `premake`, `pmax_rows_estimate`, `oldest_partition`, `newest_partition`, `maintenance_last_run`, `seconds_since_last_run`, `last_status`, `errors_24h`, `alerts_24h`, `partitions_left`, `event_scheduler` |

## Public tables

The column lists of `part_config`, `part_log`, `part_settings`, `part_async_queue`, `part_throttle` and `part_export` are in `tests/test-api-surface.sql` and in the
reference, [mysql_partman.md](mysql_partman.md).

## Changes in 1.3.0

No public routine, parameter, view or column changed. One setting is new: `raise_on_error` in `part_settings`, off when
it has no row. Calls that lost rows, or that ran with wrong or unsafe input, are now refused with a `partman: ` error;
[CHANGELOG.md](../CHANGELOG.md) lists each one.

## Additions in 1.2.0 and in 1.1.0

Every change in 1.2.0 and in 1.1.0 is an addition, as the rules above allow in a minor release:

| Addition | Kind |
| --- | --- |
| `export_partition`, `export_pending`, `record_export`, `restore_partition`, `convert_verify`, `convert_cutover` | new routines |
| `part_config.export_target`, `export_format`, `export_warm_retention` | trailing columns, after `created_at` |
| `part_export` | new table |
| `status.event_scheduler` | trailing column of the view |
| 1.2.0: option `time_zone` of `create_partition` (`DATE` and `DATETIME` tables; stored in the existing `part_config.time_zone`) | new optional key; without it nothing changes |
| option `dry_run` of `partition_data_proc` and `undo_partition_proc` | new optional key |
| `part_log.action` values `export`, `export_drop`, `restore`, `convert_verify`, `convert_cutover` | new values |
| a second `partition_data_proc` over a finished copy copies only the new rows (it raised a duplicate key error) | a call that failed now works |
| `run_maintenance` logs an alert for a `time` partition whose name differs from its bound | new alert, nothing renamed |

The snapshot in `tests/test-api-surface.sql` pins the routines, their parameters, and the columns of the views and
of the six tables.

## 1.0.0 freeze

Accepted by the maintainer on 2026-11-13 and in force from 1.0.0:

| Point | Recommendation | Why |
|---|---|---|
| Names of the 0.7.0 options (`datetime_string`, `text_format`) | frozen as they are | they mirror the pg_partman option names; renaming after 1.0.0 would need a deprecation cycle |
| Values accepted by `partition_type` for UUID | freeze `uuid` as a value; keep UUID *methods* labeled experimental in the docs | the UUID layout depends on server behavior that differs between MySQL and MariaDB |
| MariaDB support | drop the "experimental" label at 1.0.0 | the full suite passes on 10.11 and 11.4 (5030 assertions) |
| Managed services | ship 1.0.0 with the simulated checklist and keep the real RDS/Aurora run as a post-1.0.0 task | needs a real instance; a failure there would be a bug fix, not an API change |

