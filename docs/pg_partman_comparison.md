# Coming from pg_partman

A one-page map for people who know [pg_partman](https://github.com/pgpartman/pg_partman) and want to find the same
thing in mysql_partman. The baseline is pg_partman 5.x with native partitioning (scope.md uses 5.5.0). For the
item-by-item status of every pg_partman object, see [parity.md](parity.md). For why the design differs, see
[scope.md](scope.md#mysql-is-not-postgresql-what-changes).

Words used below: "not available" means mysql_partman has nothing for it, and the reason is given. Everything about
mysql_partman comes from this repository (`docs/`, `sql/`, `tests/`). For pg_partman, a cell says "not verified"
when it is not stated in the pg_partman documentation this page was written from.

## Concepts

| pg_partman | mysql_partman | Notes |
|---|---|---|
| `create_parent` | `create_partition(table, control, interval, options)` and `create_parent(table, control, type, interval, premake)` | `create_parent` is a wrapper over `create_partition`. The table is partitioned in place by one `ALTER TABLE ... PARTITION BY`. An empty table is the normal case; a table with rows needs `allow_copy`. See [create_partition](mysql_partman.md#create_partition) |
| `run_maintenance`, `run_maintenance_proc` | `run_maintenance()`, `run_maintenance_table(table, analyze, dry_run)`, `run_maintenance_proc(wait, analyze)`, and the event `run_maintenance_event` | Always procedures, never functions (stored functions cannot run DDL). See [run_maintenance](mysql_partman.md#run_maintenance) |
| background worker (`pg_partman_bgw.*`) | MySQL event scheduler: event `run_maintenance_event`, settings in table `part_settings` | No daemon, no shared library. The scheduler must be on (`event_scheduler`); cron calling `run_maintenance()` works too. `pg_partman_bgw.dbname` and `.role`: `maintenance_event_definition` returns the `CREATE EVENT` text for one event per schema, with its own DEFINER (since 0.9.0). See [Scheduling](mysql_partman.md#scheduling) |
| `part_config` | `part_config` | Same name, different columns: `table_schema` + `table_name` instead of `parent_table`, `control_column` + `control_type` instead of `control`, plus `partition_method`, `has_pmax`, `time_zone`, lock settings. See [part_config](mysql_partman.md#part_config) |
| `premake` | `premake` | Default 4. Maintenance keeps that many empty partitions ahead |
| `retention` | `retention` | Interval for time tables, id count for id tables. The newest partition is never dropped |
| `retention_keep_table` | `retention_keep_table` | Default 1. pg_partman detaches the partition; here it is exchanged (`EXCHANGE PARTITION`) into a plain table named `<table>_<partition>`, then the empty partition is dropped. Refused on subpartitioned tables |
| `retention_schema` | `retention_schema` | Schema that receives the archive tables |
| `retention_keep_index` | `retention_keep_index` | Drops the secondary indexes of the archive table when 0 |
| `infinite_time_partitions` | `infinite_time_partitions` | Default is 1 here, because an outgrown `pmax` is expensive; the pg_partman default is false |
| `partition_data_proc` | `partition_data_proc(table, source_table, options)` | Moves rows from a plain table (or drains `pmax`) in batches, one transaction each, resumable. Batches by rows (`batch_size`) or, with option `batch_interval` (0.9.0), by one partition interval per batch, skipping empty ones. Option `order` matches `p_order`. Option `method` `stage` (0.8.0) drains `pmax` through a staging table without a blocking REORGANIZE |
| `partition_gap_fill` | `partition_gap_fill` | Splits partitions wider than the interval |
| `undo_partition`, `undo_partition_proc` | `undo_partition(table, keep_config)` (blocking `REMOVE PARTITIONING`), `undo_partition_proc(table, target_table, options)` (batched) | |
| `show_partitions`, `show_partition_info`, `show_partition_name` | same names, plus views `partitions` and `status` | Result sets. See [Inspection](mysql_partman.md#inspection) |
| `dump_partitioned_table_definition` | `dump_partitioned_table_definition` | See [reference](mysql_partman.md#dump_partitioned_table_definition) |
| `datetime_string` | `datetime_string` option (0.7.0) | A `DATE_FORMAT` pattern for the date part of partition names (tokens `%Y %m %d %H %i %s` and `_`), not free text. Stored in `part_config.datetime_string` |
| `time_encoder`, `time_decoder` | `time_encoder` and `time_decoder` options (0.9.0), plus the `text_format`, `epoch` and `uuid` options | User functions are named as `schema.function` (integer or `CHAR`/`VARCHAR` column; one parameter, `DETERMINISTIC`, checked at create time, see [Custom encoder](mysql_partman.md#custom-encoder)). Procedures call them through dynamic SQL; the views `partitions` and `status` cannot, so `partitions` shows stored bounds and `status.premade` is NULL. The fixed sets stay for columns that need no function: `text_format` is one of `datetime`, `date`, `compact`, `iso8601`, `yyyymmdd`; `epoch` is `seconds` to `nanoseconds` on integer columns; `uuid` is `"v7"` on `BINARY(16)` or text, `"v1"` on `BINARY(16)` (from `UUID_TO_BIN(UUID(), 1)`). See [Text time columns](mysql_partman.md#text-time-columns), [Integer epoch columns](mysql_partman.md#integer-epoch-columns), [UUID](mysql_partman.md#uuid-v1-swapped-and-v7-as-text) |
| (no pg_partman counterpart) tiered storage | hot, warm and cold: `export_partition`, `export_pending`, `record_export`, `part_config.export_target`, `export_format`, `export_warm_retention`, table `part_export` (1.1.0) | pg_partman detaches or drops old partitions. Here an archive table can be exported to S3 (Aurora MySQL) or a directory, and is dropped only after the counts match. See [tiered_storage.md](tiered_storage.md) |
| (no pg_partman counterpart) converting a plain table | `convert_verify` and `convert_cutover` (1.1.0) | The swap is one atomic `RENAME TABLE`, with a checksum before and after, and a rollback. See [migrate_to_partman.md](migrate_to_partman.md) |
| template table (`template_table`) | not available | Not needed: partitions of one MySQL table share its definition, indexes and privileges |
| default partition | `pmax VALUES LESS THAN (MAXVALUE)` | Plays the default partition for RANGE layouts. It must stay empty: splitting it while empty is metadata-only, with rows it is a blocking copy. `check_default` counts its rows; maintenance repairs small amounts (`pmax_repair_max_rows`). Option `"pmax": false` gives a layout with no catch-all. LIST layouts have none |
| sub-partitioning (`create_sub_parent`, `part_config_sub`) | `sub_partition_method`, `sub_partition_expr`, `sub_partitions` options | One level, HASH or KEY only; the subpartition columns live in `part_config`. Time-in-time or time-in-id subpartitions are not available: MySQL allows only HASH/KEY subpartitions. See [Subpartitions](mysql_partman.md#subpartitions) |
| `p_jobmon`, pg_jobmon | `part_log` plus views `status` and `partitions` | Always on, with purge (`log_retention_days`). There is no pg_jobmon to plug in |
| constraint columns (`constraint_cols`, `apply_constraints`) | not available | MySQL prunes only on the partition key |
| `maintenance_role`, `detach_before_drop`, `ignore_default_data`, `optimize_constraint`, `inherit_privileges` | not available | `maintenance_role` and `inherit_privileges`: no equivalent mechanism, partitions share the table privileges. `detach_before_drop`: there is no detach, retention exchanges the partition (`retention_keep_table`) or drops it. `ignore_default_data`: no column, rows in `pmax` are alerted by `check_default` and small amounts are repaired (`pmax_repair_max_rows`). `optimize_constraint`: MySQL prunes only on the partition key. See [parity.md](parity.md) |
| per-partition privileges and replica identity | not available | Partitions have neither |
| per-partition tablespace | `partition_data_directory` option (`DATA DIRECTORY`) | `TABLESPACE` is not available: MySQL refuses shared tablespaces for partitioned tables |
| `partition_data_async` | `partition_data_async(table, options)`, `partition_data_async_cancel(job_id)`, `partition_data_async_run()` (0.9.0) | A job is a row in `partman.part_async_queue`, worked off by the event `partition_data_async_event` (created disabled, every minute) or by `partition_data_async_run`; each tick is one run of `partition_data_proc` on the pmax drain, so the caller does not wait. No background worker process is involved |
| online partitioning of a live table | recipe in [migrate_to_partman.md](migrate_to_partman.md#b-new-table-partition_data_proc-swap); the `dry_run` option of `create_partition` prints the `ALTER` and gh-ost, pt-online-schema-change and spirit command lines (the command lines are not exercised by CI) | Scheduled maintenance never copies a table |

Not verified: whether `datetime_string` and `p_jobmon` are still present in every pg_partman 5.x minor release.
They are listed in the pg_partman 5.5.0 clone that [parity.md](parity.md) was built from.

## MySQL limits that shape the design

**At most 8192 partitions per table.** This counts subpartitions too (`partitions * sub_partitions`). A 1 second
interval fills it in hours, so short intervals need a short `retention`. mysql_partman checks the limit before any
DDL, refuses to pass it, and `status.partitions_left` shows what remains. `max_partitions_per_run` (default 100)
stops one maintenance run from creating a flood of partitions after a long pause; it logs an alert instead.

**The partition column must be in every unique key.** Every `PRIMARY KEY` and `UNIQUE` index has to include the
partitioning column, so a unique key on another column stops being unique across partitions. `create_partition`
checks this before any DDL and explains it. `check_unique(table)` lists every key and whether it contains the
control column. See the [FAQ](faq.md#can-i-keep-a-unique-key-on-another-column).

**No foreign keys on partitioned InnoDB tables.** Neither a partitioned table's own foreign keys nor foreign keys
pointing to it are allowed. Registration refuses such tables; the integrity checks move to the application or to
`CHECK` constraints. See the [FAQ](faq.md#why-are-foreign-keys-not-supported).

**Stored functions cannot run dynamic SQL.** Anything that reads a user table or runs DDL is a `PROCEDURE`, and
"return values" are result sets or `OUT` parameters. That is why `run_maintenance` and `show_partitions` are
`CALL`ed. It is also why `time_encoder`/`time_decoder` are called by a procedure (`_encode_time_by`, `_decode_value_by`)
and why the views cannot decode a custom bound.

**DDL is not transactional.** Every DDL statement commits by itself, so a failed run can leave work half done.
Each statement is logged in `part_log`, and maintenance is re-entrant: the next run finds what is missing and
continues. Positional parameters have no defaults, so `NULL` means "default" and the less common settings go in a
JSON `options` argument.

## A migration mindset

- **Think "one table with slices", not "a parent with children".** There is no template table, no `ATTACH` and no
  per-child indexes or grants. You manage one table; the partitions are rows in `information_schema.PARTITIONS`.
- **Keep `pmax` empty.** It replaces the default partition, but unlike pg_partman's default it is expensive to
  clear once it holds rows. Watch `check_default` and the `status` view, and keep `premake` ahead of your clock.
- **Check the keys first.** Run `check_unique` on the table before you plan anything, and remove foreign keys. These
  two cause most refusals.
- **Pick the control column form.** `DATETIME`/`DATE` use `RANGE COLUMNS`; `TIMESTAMP` uses `RANGE (UNIX_TIMESTAMP())`
  and stores the session time zone; integer epochs, text times and UUIDs each have an option from the table above.
- **Plan the move of existing data separately.** `allow_copy` is one blocking `ALTER`; a new table plus
  `partition_data_proc` and a rename is the online path. Neither runs from scheduled maintenance. Read
  [migrate_to_partman.md](migrate_to_partman.md) and the [FAQ](faq.md#how-does-it-differ-from-pg_partman).
