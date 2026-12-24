# Scope and roadmap

mysql_partman aims to be for MySQL what [pg_partman](https://github.com/pgpartman/pg_partman)
is for PostgreSQL: the standard, boring, well-tested way to create and maintain
partitions. This document fixes what "parity" means, what is out of scope, and what each release delivered. The
baseline is pg_partman 5.5.0 (July 2026). For the current status of each item, [parity.md](parity.md) is the
source of truth; if a row here disagrees with it, parity.md is right.

Companion documents:

- [parity.md](parity.md): the item-by-item gap matrix with the current status.
- [architecture.md](architecture.md): how it is built.
- [mysql_partman.md](mysql_partman.md): reference for every object.
- [mysql_partman_howto.md](mysql_partman_howto.md): step-by-step examples.
- [testing.md](testing.md): test suite design and the mapping to pg_partman's tests.
- [best_practices.md](best_practices.md): MySQL partitioning practices the design follows.

## Goals

1. **Easy to adopt.** One SQL file to install, one `CALL` to manage a table, an
   EVENT (or cron) to keep it maintained. No daemon, no language runtime, no SUPER.
2. **Safe by default.** Cheap metadata-only DDL in the normal path, short lock
   waits with retry, never a surprise table copy, never data loss without an
   explicit setting, no action on read-only replicas.
3. **Familiar to pg_partman users.** Same vocabulary (`create_parent`,
   `run_maintenance`, `part_config`, `premake`, `retention`, `partition_data_proc`,
   `undo_partition`, `show_partitions`, `check_default`), same documentation layout,
   same kind of test suite.
4. **Observable.** Everything maintenance does or refuses to do is in `part_log`;
   status views are ready for exporters.
5. **Portable.** MySQL 8.0, 8.4 LTS and the current innovation/LTS release;
   RDS/Aurora and other managed services; MariaDB 10.11 and 11.4 as supported targets (status: [mariadb.md](mariadb.md)).

## Non-goals

- Sharding or cross-server partitioning.
- Online schema change. Converting a large live table is delegated to gh-ost,
  pt-online-schema-change or spirit; mysql_partman generates the definition and
  takes over afterwards.
- A daemon or external scheduler. The event scheduler or any cron is enough.
- Supporting MySQL 5.7 or older.

## MySQL is not PostgreSQL: what changes

| pg_partman concept | MySQL reality | mysql_partman answer |
|---|---|---|
| Child tables with their own name, indexes, privileges | Partitions are part of one table; they share definition, indexes and privileges | No template table, no privilege/index/constraint inheritance functions. Children are partitions named `p<suffix>` |
| DEFAULT partition | RANGE has `MAXVALUE` only; LIST has no default (MariaDB does) | `pmax VALUES LESS THAN (MAXVALUE)` plays the default (option `pmax false` and LIST layouts have none and are grown with `ADD PARTITION`). It must stay empty: splitting it while empty is metadata-only, splitting it with rows is a blocking copy |
| `ATTACH`/`DETACH PARTITION` | `EXCHANGE PARTITION` swaps a partition with a plain table | Retention with `retention_keep_table` exchanges into `<table>_<partition>`, then drops the empty partition |
| Any column type and any interval | `RANGE COLUMNS` takes integers, DATE, DATETIME, strings, binary; TIMESTAMP needs `RANGE (UNIX_TIMESTAMP(col))` | `partition_method` records which form a table uses; create_parent picks it from the column type |
| Partition key free of unique constraints | Every PRIMARY/UNIQUE key must include the partition column; no foreign keys | create_parent validates and explains before any DDL |
| Transactional DDL | Every DDL commits implicitly | Each statement is logged; maintenance is re-entrant and catches up after a failure |
| Background worker + GUCs | Event scheduler | `run_maintenance_event` + `part_settings` table |
| Named parameters with defaults | Positional parameters only, no defaults | Short positional signatures for the common case, a JSON `p_options` argument for everything else, `NULL` always means "default" |
| Functions can run dynamic SQL | Stored functions cannot `PREPARE` | Anything that reads a user table or runs DDL is a PROCEDURE; "return values" are result sets or OUT parameters |
| pg_jobmon | Nothing equivalent | `part_log` and status views are built in |
| Constraint exclusion on extra columns (`constraint_cols`, `optimize_constraint`) | Pruning only uses the partition key | Not applicable |
| Sub-partitioning of any type, any depth | One level; subpartitions only HASH or KEY | `create_partition` options `sub_partition_*` (0.7.0) |
| Per-partition tablespaces (`TABLESPACE` on a partition) | MySQL 8.0 and later refuse a shared (general) tablespace for a partitioned table: `A partitioned table is not allowed in a shared tablespace`. Only `DATA DIRECTORY` (a file-per-table `.ibd` in a directory listed in `innodb_directories`) places a partition | `partition_data_directory` only (0.7.0); there is no `partition_tablespace` option |
| pgTAP | myTAP is dormant and cannot check RANGE COLUMNS | Small vendored TAP library in `tests/tap` plus a docker matrix |

## Parity matrix

Status: **done** (released, or in 0.9.0), **in progress**, **partial** (works with a narrower scope,
stated), **not planned** (no MySQL equivalent or decided against), **differs** (exists with different semantics,
explained in the reference).

### Creation

| pg_partman | mysql_partman | Status |
|---|---|---|
| `create_partition` / `create_parent` | `create_parent(table, control, type, interval, premake)` and `create_partition(table, control, interval, options)` | done (0.3.0) |
| time control: date, timestamp, timestamptz | DATE, DATETIME via RANGE COLUMNS; TIMESTAMP via `RANGE (UNIX_TIMESTAMP())` | done (0.5.0) |
| id control with interval | integer columns, RANGE COLUMNS | done |
| `p_offset_id` | `offset_id` option | done (0.3.0) |
| epoch: seconds, milliseconds, microseconds, nanoseconds | `epoch` option on integer columns | done (0.5.0) |
| text/uuid control with encoder/decoder (UUIDv7) | `BINARY(16)` UUIDv7, option `uuid`: bounds are the smallest UUID of the boundary instant. Text UUIDs (`CHAR(36)`) with `uuid: "v7"` and `"v1"` on `BINARY(16)` since 0.7.0. Arbitrary encoder and decoder functions: see [design_time_encoder.md](design_time_encoder.md) | UUID methods done (0.5.0, text and v1 in 0.7.0), experimental; arbitrary encoder and decoder in progress |
| list partitioning for id interval 1 | `LIST COLUMNS` (option `list`), one partition per id, no catch-all | done (0.5.0) |
| numeric control (experimental) | not allowed by RANGE COLUMNS | not planned |
| intervals from 1 second up | second, minute, hour, day, week, month, year multiples; sub-day intervals must divide one day | done (minute and up 0.3.0, second 0.7.0) |
| `p_date_trunc_interval` | `date_trunc_interval` option | done (0.3.0) |
| `p_start_partition` | `start_partition` option | done (0.3.0) |
| `p_default_table` | `pmax` is created by default; option `pmax false` for a strict layout with no catch-all, grown with `ADD PARTITION` | done (0.5.0) |
| `p_template_table`, property inheritance | partitions share the table definition | not planned |
| `p_constraint_cols`, `apply_constraints`, `drop_constraints`, `reapply_constraints_proc` | pruning only on the partition key | not planned |
| `create_partition_time`, `create_partition_id` | same names; create every partition up to the one holding `p_until`, by splitting `pmax` (`ADD PARTITION` without `pmax`) | done (0.4.0; no-`pmax` and LIST in 0.5.0) |
| `create_sub_partition` / `create_sub_parent` | `create_partition` options `sub_partition_method`, `sub_partition_expr`, `sub_partitions` (HASH/KEY only), adoption of subpartitioned tables; `retention_keep_table` refused | done (0.7.0) |
| per-partition tablespace | `partition_data_directory` option (`DATA DIRECTORY`); `TABLESPACE` is out: MySQL refuses shared tablespaces for partitioned tables | partial: `DATA DIRECTORY` done (0.7.0), `TABLESPACE` not planned |
| name length limit handling | partition names are short by construction; archive table names are cut to 64 as `<table prefix>_<8 hex SHA-256>_<partition>` | done (0.3.0) |
| adopt an existing partitioned table | supported when the layout is compatible, including legacy `TO_DAYS`, `TO_SECONDS`, `YEAR` and `UNIX_TIMESTAMP` layouts, epoch, UUIDv7 and one-id `LIST COLUMNS` | done (0.5.0) |

### Maintenance

| pg_partman | mysql_partman | Status |
|---|---|---|
| `run_maintenance(p_parent_table, p_analyze, p_jobmon)` | `run_maintenance()` and `run_maintenance_table(table, analyze, dry_run)` | done (0.3.0) |
| `run_maintenance_proc(p_wait, ...)` | `run_maintenance_proc(wait, analyze)` | done (0.3.0) |
| background worker, `pg_partman_bgw.*` GUCs | `run_maintenance_event`, `part_settings` | done (event and `part_settings`) |
| premake with catch-up after missed runs | same | done |
| `infinite_time_partitions` | same column; **default on** because an outgrown `pmax` is expensive in MySQL | done (0.3.0, differs) |
| `automatic_maintenance` | same | done |
| `maintenance_order` | same | done (0.3.0) |
| `maintenance_last_run` | same | done (0.3.0) |
| advisory lock against concurrent runs | `GET_LOCK` | done |
| no-op on replicas (`pg_is_in_recovery`) | no-op when `read_only`/`super_read_only`; Group Replication primary check (0.6.0) | done (0.3.0; Group Replication 0.6.0, live test `tests/replication/group.sh`) |
| per-set error isolation | same | done |
| `p_analyze`, `run_analyze` | `ALTER TABLE ... ANALYZE PARTITION` on the partition that stopped being current (the one before it, when new partitions were created); `run_analyze` runs `ANALYZE TABLE` | done (0.3.0, `run_analyze` 0.4.0) |
| `check_default` | `check_default(exact_count)`: rows in `pmax` per table | done (0.4.0) |
| `partition_gap_fill` | splits partitions wider than the interval | done (0.4.0, differs) |
| `show_partitions`, `show_partition_info`, `show_partition_name` | same names, result sets; plus view `partitions` | done (0.4.0) |
| `dump_partitioned_table_definition` | same | done (0.4.0) |
| dry run (pg_partman has it only in `reapply_constraints_proc`) | on every maintenance and data-movement entry point | done |
| lock wait handling (`p_lock_wait`, `p_lock_wait_tries`) | per-table `lock_wait_timeout`, `lock_retries`, `lock_retry_sleep`; pre-check for long transactions holding metadata locks | done (0.3.0) |

### Retention

| pg_partman | mysql_partman | Status |
|---|---|---|
| `retention` (interval or id count) | same | done |
| `retention_keep_table` (default true: detach) | same; default true: exchange into `<table>_<partition>` | done (default changed in 0.3.0) |
| `retention_schema` | same | done |
| `retention_keep_index` | drop secondary indexes of the archive table when false | done (0.3.0) |
| drop of very large partitions | exchange first (`retention_keep_table`), drop the archive off peak; hard link helper proposed in docs/design_large_drop.md | design (0.9.0) |
| `retention_keep_publication`, `detach_before_drop`, `maintenance_role`, `inherit_privileges` | no equivalent mechanism | not planned |
| `drop_partition_time`, `drop_partition_id` | same names; `drop_partition(table, options)` adds `keep_index` and `reference_timestamp` | done (0.4.0; `drop_partition` 0.9.0) |
| never drop the newest partition | same | done |

### Data movement

| pg_partman | mysql_partman | Status |
|---|---|---|
| `partition_data_time`, `partition_data_id`, `partition_data_proc` with `p_source_table` | `partition_data_proc(table, source_table, options)`: batched copy/move by primary key from a plain table into the managed one | done (0.6.0) |
| `p_order` of `partition_data_proc` | `order` option (`ASC` default, `DESC`): pages the source by primary key, highest keys first with `DESC`; not for the pmax drain | done (0.7.0) |
| moving rows out of the default | `partition_data_proc` with no source: creates the missing partitions under `pmax`'s rows, in slices of `batch_size` rows; option `method` `stage` (0.8.0) moves them through a staging table with row locks only | done (0.6.0, `stage` 0.8.0) |
| `partition_data_async` | `partition_data_async`, `partition_data_async_cancel`, `partition_data_async_run`, table `part_async_queue`, event `partition_data_async_event` (disabled until enabled) | done (0.9.0) |
| offline partitioning of an existing table | `create_partition` with `allow_copy`: one blocking `ALTER TABLE ... PARTITION BY` | done (0.6.0) |
| online partitioning of an existing table | howto: build `<table>_new`, `partition_data_proc`, rename swap; or generated gh-ost / pt-osc / spirit command lines | done: howto and `docs/migrate_to_partman.md` (0.6.0); the `dry_run` option of `create_partition` generates gh-ost, pt-osc and spirit command lines (spirit in 0.9.0), which CI checks for quoting but does not run |
| `undo_partition`, `undo_partition_proc` | `undo_partition(table, keep_config)` (`REMOVE PARTITIONING`, blocking copy) and `undo_partition_proc(table, target_table, options)` (batched) | done (0.6.0) |
| `config_cleanup` | same | done (0.4.0) |
| tiered storage (no counterpart: pg_partman detaches or drops) | hot, warm and cold: `export_partition`, `export_pending`, `record_export`, `restore_partition`, columns `export_target`, `export_format`, `export_warm_retention`, table `part_export`, `bin/export_parquet.sh`; the cold step of `run_maintenance` | done (1.1.0), beyond pg_partman |
| restore of cold data (no counterpart: pg_partman has no cold tier) | `restore_partition`: the verified export loaded back into the archive table `<table>_<partition>`, count compared with the manifest; two calls on MySQL (`LOAD DATA` is refused in a routine), one on MariaDB; Parquet is not restored by the server | done (1.1.0), beyond pg_partman |
| safe conversion of a plain table (no counterpart) | `convert_verify` (count and checksum) and `convert_cutover` (one atomic `RENAME TABLE`, tail copy, strict verification, `rollback`, `dry_run`) | done (1.1.0), beyond pg_partman |

### Sub-partitioning

| pg_partman | mysql_partman | Status |
|---|---|---|
| `part_config_sub`, any type, any depth | one level, HASH or KEY, columns in `part_config` | done (0.7.0, differs) |
| `check_subpartition_limits`, `sub_partition_set_full`, `stop_sub_partition` | subpartitions are created by MySQL with each new partition | not planned |

### Operations

| pg_partman | mysql_partman | Status |
|---|---|---|
| pg_jobmon integration | `part_log`, views `status` and `partitions`, log purge | done (log purge 0.3.0, views 0.4.0) |
| `dump_partition.py` | `bin/dump_partition.sh`: dump archive tables with a SHA-256 file, verify, then drop only with `--drop` | done (0.6.0) |
| `check_unique_constraint.py` | `check_unique(table)` | done (0.4.0) |
| `vacuum_maintenance.py` | `run_analyze` covers the statistics need; no transaction id freezing in MySQL | not planned |
| extension packaging, `updates/*--*.sql` | generated `dist/mysql_partman--<version>.sql`, `updates/mysql_partman--<from>--<to>.sql`, `partman.version()` | done |
| `partman_maintainer` role, non-superuser operation | `bin/create_definer.sql`, a least-privilege definer (0.6.0); install without SUPER needs `log_bin_trust_function_creators = 1` when the binary log is on; not run on real RDS/Aurora yet | done (0.6.0); the run on real RDS and Aurora is open |
| RLS on config tables | no row-level security in MySQL | not planned |
| pgTAP suite, CI on every supported major | TAP suite in SQL, docker matrix, GitHub Actions | done |

## Ideas adopted from the MySQL ecosystem

| Idea | Source |
|---|---|
| Split only an empty catch-all; keep N empty partitions ahead; alert when they run low | Let's Encrypt partition manager (`num_empty`), Rick James' partition maintenance notes |
| One install file, settings in a table, EVENT that calls one procedure | yahoo/mysql_partition_manager, mysql-sys |
| Discover partitions from `information_schema.PARTITIONS`, name them by boundary | Rick James, Let's Encrypt |
| Frequent idempotent maintenance that heals after a missed run | Rick James |
| Dry run as a reviewable plan; execution is explicit | pt-online-schema-change `--dry-run`/`--execute`, Let's Encrypt `--noop` |
| Short `lock_wait_timeout`, retry, check metadata-lock holders first | Percona MDL guidance, gh-ost cut-over |
| Benign states are not failures (empty table, single partition) | Let's Encrypt issues 79, 80, 86, 93 |
| ADD and DROP as separate statements, never mixed with other changes | Vitess schemadiff |
| Refuse EXCHANGE when the table has INSTANT-added columns | MySQL manual, EXCHANGE limitations |
| Build script that produces one install file with a chosen DEFINER | mysql-sys `generate_sql_file.sh` |
| Docker version matrix instead of sandboxes | gh-ost localtests (dbdeployer is archived) |
| Config as data with global defaults and per-table overrides | Zabbix partitioning script pain points |
| Status view for exporters | Let's Encrypt Prometheus output |
| Batched, resumable row movement with sleep between batches | pt-archiver, spirit checkpoints |

## Release history

What each release delivered, in short; the full list is in [CHANGELOG.md](../CHANGELOG.md). Every release ends with
all tests green on the full matrix, reference and howto updated, a CHANGELOG entry, a version bump and an upgrade
script from the previous version.

### 0.1.0 MVP

`part_config`, `part_log`, `create_parent` (time on DATE/DATETIME, id), premake by
splitting an empty `pmax`, `pmax` alert and repair, retention by DROP or EXCHANGE,
dry run, lock wait retry, hourly event, shell test harness on three images.

### 0.2.0 Foundations

- Source split one object per file under `sql/`; `build.sh` generates
  `dist/mysql_partman--<version>.sql` with an optional `--definer`.
- `partman.version()`; `part_settings` with global defaults; `updates/` convention.
- TAP library in `tests/tap`; existing cases ported to `tests/test-*.sql`;
  multi-session cases in `tests/shell`; runner over the image matrix.
- GitHub Actions workflow running the matrix.
- CHANGELOG.

### 0.3.0 Maintenance engine parity

- `create_partition(table, control, interval, options)` with `premake`,
  `start_partition`, `offset_id`, `date_trunc_interval`, `automatic_maintenance`,
  `infinite_time_partitions`, retention keys.
- Sub-day intervals (`minute`, `hour`) and the `p20261110_130000` name format.
- `maintenance_order`, `maintenance_last_run`, `infinite_time_partitions`,
  `retention_keep_index`; `retention_keep_table` defaults to 1.
- `run_maintenance_table(table, analyze, dry_run)`, `run_maintenance_proc(wait, analyze)`.
- Safety: skip on `read_only`; metadata-lock/long-transaction pre-check;
  `pmax_repair_max_rows` threshold; refuse EXCHANGE on tables with instant columns.
- ANALYZE of the newly current partition; `part_log` purge.

### 0.4.0 Inspection and manual operations

`show_partitions`, `show_partition_info`, `show_partition_name`, `check_default`,
`create_partition_time`, `create_partition_id`, `drop_partition_time`,
`drop_partition_id`, `partition_gap_fill`, `dump_partitioned_table_definition`,
`config_cleanup`, `run_analyze`, `check_unique`, views `partitions` and `status`.

### 0.5.0 Control types

TIMESTAMP via `RANGE (UNIX_TIMESTAMP())`; integer epoch (s, ms, us, ns); adoption
of legacy `RANGE (TO_DAYS|TO_SECONDS|YEAR|UNIX_TIMESTAMP(col))` layouts;
`LIST COLUMNS` for id interval 1; layouts without `pmax`; UUIDv7 (experimental).

### 0.6.0 Data movement

`partition_data_proc` (source table and pmax drain), offline partitioning
(`allow_copy`), the online recipe (howto and `docs/migrate_to_partman.md`),
`undo_partition`, `undo_partition_proc`. Generated gh-ost / pt-osc / spirit command lines are done
(`dry_run`). Pausing on source-side load (`max_threads_running`, `max_history_length`) and on the Group Replication applier
queue came in 0.9.0, and so did the `max_lag` pause, as an external throttle flag set by a replica watcher (`throttle_set`, `bin/throttle_on_replica_lag.sh`).

### 0.7.0 Sub-partitioning and partition options

`sub_partition_*` options (HASH/KEY), adoption of subpartitioned layouts, 8192 limit
accounting with subpartitions, per-partition `DATA DIRECTORY` (`TABLESPACE` is not possible, see MySQL limits).

### 0.8.0 Operations

`bin/dump_partition.sh`, `bin/create_definer.sql` with the least-privilege install test, the RDS/Aurora notes in
`managed_services.md`, exporter query examples in `monitoring.md`, and the `stage` method of the pmax drain. The
Group Replication primary check is done (0.6.0) and covered by `tests/replication/group.sh` (two nodes, run by the `group-replication` CI job, not by `tests/run.sh`). Open: the managed-services checklist run on
real instances. A transportable-tablespace export helper is not built and is not tracked in
[parity.md](parity.md).

### 0.9.0 MariaDB, then 1.0.0

MariaDB 10.11 and 11.4 run the whole suite in CI with the same install file and runtime branches (experimental
until 1.0.0; status in [mariadb.md](mariadb.md)). `SYSTEM_TIME` tables are refused. Not done for MariaDB:
`CONVERT PARTITION TO TABLE`, `DROP PARTITION IF EXISTS`. 1.0.0: upgrade path tested from every released version,
migration guides (hand-rolled procedures, yahoo partition manager, Zabbix scripts), license chosen, API frozen.

### 1.1.0 Tiered storage and safe conversion

Beyond pg_partman, and tracked in [parity.md](parity.md). The cold tier exports archive tables (warm) to S3 on Aurora MySQL
or to a directory, writes a manifest (`part_export`), and drops an archive table only after a verified export;
Parquet is written by the client script `bin/export_parquet.sh` and registered with `record_export`
([design_tiered_storage.md](design_tiered_storage.md)). `convert_verify` and `convert_cutover` finish the
online conversion of a large plain table. `dry_run` reaches `partition_data_proc` and `undo_partition_proc`,
`status` gains `event_scheduler`, and maintenance alerts on a partition whose name does not match its bound.
`restore_partition` loads a verified export back into an archive table (two calls on MySQL). Not done: restoring Parquet on the server, server-side Parquet, a real Aurora S3 run.

## Open decisions

- License: decided, Apache-2.0 (see `LICENSE`).
- UUIDv7 support depends on how reliably binary boundaries round-trip through
  `information_schema.PARTITIONS`; it stays experimental. `create_partition` reads the bounds back and refuses
  with a clear error when they do not match; it passes the suite on 8.0.39, 8.4 and the latest image.
