# Parity with pg_partman

An item-by-item gap matrix between mysql_partman 1.2.0 and pg_partman, for maintainers deciding what to
build next. User-facing map: [pg_partman_comparison.md](pg_partman_comparison.md). Milestone view:
[scope.md](scope.md). This page is stricter than scope.md: a row says `done` only when the behaviour is listed in the
section of [CHANGELOG.md](../CHANGELOG.md) for its release or an earlier one, or exists in `sql/` with a test.

Sources: the pg_partman 5.5.0 clone (`doc/pg_partman.md`, `sql/functions`, `sql/procedures`, `sql/tables/tables.sql`,
`test/`) as read for the 0.6.0 version of this page, and this repository (`sql/`, `tests/`, `docs/`, `CHANGELOG.md`).
pg_partman names were not re-checked against a newer pg_partman release; names that are not in the old page are not
listed.

Status values: `done`, `partial` (works with a narrower scope, stated), `in progress`, `open` (not built, wanted),
`not planned` (no MySQL equivalent or decided against, with the reason). `done, differs: <reason>` means the item is
built and tested but behaves differently from pg_partman, for the stated reason; filter on it to list those rows.

## 1. Functions and procedures

### 1.1 Documented in `doc/pg_partman.md`

| pg_partman | mysql_partman | status |
|---|---|---|
| `create_partition` | `create_partition(table, control, interval, options)` | done |
| `create_parent` | `create_parent(table, control, type, interval, premake)`, wrapper over `create_partition` | done |
| `create_sub_partition` | `create_partition` options `sub_partition_method`, `sub_partition_expr`, `sub_partitions` | done (0.7.0), partial: HASH and KEY only, one level; RANGE or LIST subpartitions do not exist in MySQL |
| `partition_data_time`, `partition_data_id`, `partition_data_proc` | `partition_data_proc(table, source_table, options)` | done, differs: batches by rows instead of by interval (0.6.0), resumable; `p_analyze` is option `analyze` (0.9.0, default false); `p_batch_interval` and `p_batch_count` are option `batch_interval` (one partition interval per batch, skipping empty ones) with `batches` (0.9.0) |
| `partition_data_async` | `partition_data_async(table, options)`, `partition_data_async_cancel(job_id)`, `partition_data_async_run()`, table `part_async_queue`, event `partition_data_async_event` | done, differs: there is no background worker process (0.9.0), so a job is a row in a queue that the event (created disabled, every minute) or a call of `partition_data_async_run` works off, one run of `partition_data_proc` per tick, resuming a run that stopped early (`batches`, `max_wait`). The pmax drain itself is as in `partition_data_proc`: blocking `REORGANIZE` slices of `batch_size` rows (default), or opt-in `"method": "stage"` (0.8.0) through a staging table with row locks only |
| `create_partition_time`, `create_partition_id` | same names | done |
| `run_maintenance`, `run_maintenance_proc` | `run_maintenance()`, `run_maintenance_table(table, analyze, dry_run)`, `run_maintenance_proc(wait, analyze)` | done, differs: always procedures, never functions, because stored functions cannot run DDL |
| `run_analyze` | `run_analyze` | done |
| `check_default` | `check_default(exact_count)`, counts rows in `pmax` | done |
| `show_partitions`, `show_partition_name`, `show_partition_info` | same names, plus view `partitions` | done |
| `dump_partitioned_table_definition` | same | done |
| `partition_gap_fill` | same, splits partitions wider than the interval | done |
| `apply_constraints`, `drop_constraints`, `reapply_constraints_proc` | none | not planned: pruning only uses the partition key |
| `reapply_privileges` | none | not planned: partitions share the table privileges |
| `stop_sub_partition` | none | not planned: the server creates subpartitions with each partition |
| `undo_partition`, `undo_partition_proc` | `undo_partition(table, keep_config)`, `undo_partition_proc(table, target_table, options)` | done (0.6.0), the second is batched and resumable |
| `config_cleanup` | same | done |
| `set_publication`, `check_version` | none | not planned: there are no publications and no extension versioning to check |
| `drop_partition_time`, `drop_partition_id` | same names, `(table, retention, keep_table, retention_schema, dry_run)` | done (0.9.0): the positional form is unchanged; `drop_partition(table, options)` adds `p_keep_index` and `p_reference_timestamp`, see 1.4 |

### 1.2 Other objects under `sql/functions` and `sql/procedures`

| pg_partman file | mysql_partman | status |
|---|---|---|
| `create_sub_parent`, `check_subpartition_limits` | the `sub_*` options; the 8192 limit counts subpartitions everywhere | done (0.7.0) |
| `calculate_time_partition_info` | internal `_time_*` helpers | done |
| `check_control_type` | `control_type` column and the type checks in `create_partition` | done |
| `check_name_length` | archive names cut to 64 characters with an 8-hex hash | done |
| `partman_safe_obj_name` | `_qi` quoting and the `_split_name` parser for `'schema.table'` | done: quoted names may hold dots and backticks (`test-split-name`, `test-odd-identifiers`, `test-mixed-case-names`) |
| `util_uuid7_time` | option `uuid: "v7"` on `BINARY(16)` or text, and `"v1"` on `BINARY(16)` | done (0.7.0 for text v7 and v1); the `BINARY(16)` v7 is experimental |
| `check_subpart_sameconfig`, `apply_cluster`, `apply_privileges`, `autovacuum_off`, `autovacuum_reset`, `inherit_parent_properties`, `inherit_replica_identity`, `inherit_template_properties` | none | not planned: one subpartition definition per table, InnoDB is clustered, no autovacuum, partitions share definition and privileges, no replica identity or template |

### 1.3 Scripts and background worker

| pg_partman | mysql_partman | status |
|---|---|---|
| `dump_partition.py` | `bin/dump_partition.sh` (SHA-256, verify, drop only with `--drop`) | done (0.6.0) |
| `check_unique_constraints.py` | `check_unique(table)` | done |
| `vacuum_maintenance.py` | `run_analyze` covers the statistics need | not planned: no transaction id freezing |
| background worker (`pg_partman_bgw.interval`, `.analyze`) | event `run_maintenance_event`, settings in `part_settings` | done, with the event scheduler instead of a worker |
| `pg_partman_bgw.dbname`, `.role` | `maintenance_event_definition(options)` returns the `CREATE EVENT` text for one event per schema, with its own schedule and DEFINER; `run_maintenance_schema(schema)` | done in 0.9.0; the procedure only returns the statement, because `CREATE EVENT` cannot run from a procedure |
| `pg_partman_bgw.jobmon`, `p_jobmon` | `part_log` and views `status`, `partitions` | not planned: logging is built in |

### 1.4 Parameter-level gaps in routines marked done

| pg_partman parameter | mysql_partman | status |
|---|---|---|
| `p_time_encoder`, `p_time_decoder` | options `time_encoder` and `time_decoder` (0.9.0, `schema.function` names, integer or `CHAR`/`VARCHAR` column), plus the fixed sets `text_format`, `epoch`, `uuid` (`v1`, `v7`) | done (0.9.0): procedures call the functions by name through dynamic SQL; the views `partitions` and `status` cannot, so `partitions` shows stored bounds and `status.premade` is NULL, see [design_time_encoder.md](design_time_encoder.md) |
| `p_control_not_null` | nullable control columns are refused | not planned: MySQL puts NULL in the lowest partition |
| `p_default_table` | option `pmax` | done, differs: the default partition is `pmax VALUES LESS THAN (MAXVALUE)` on RANGE layouts, `"pmax": false` gives none, LIST layouts have none |
| `p_template_table`, `p_constraint_cols`, `p_jobmon` | none | not planned |
| `p_interval` of one second or more | units `second`, `minute`, `hour`, `day`, `week`, `month`, `year` | done (0.7.0): seconds on `DATETIME` and `TIMESTAMP` |
| `p_keep_index` of `drop_partition_time` and `drop_partition_id` | option `keep_index` of `drop_partition` | done (0.9.0): per call; absent means the `retention_keep_index` column |
| `p_reference_timestamp` of `drop_partition_time` | option `reference_timestamp` of `drop_partition` | done (0.9.0): time tables only, wall clock in the time zone of the table |
| `p_order` (`ASC` or `DESC`) of `partition_data_*` | option `order` of `partition_data_proc` | done (0.7.0); `DESC` needs a source table |
| `partition_data` of rows already in the default without a blocking move | option `method` `stage` of `partition_data_proc` (pmax drain through a staging table, row locks only) | done (0.8.0), opt-in; the rows are out of the table until phase `in` |
| `p_ignored_columns` | option `ignored_columns` (JSON array of names) of `partition_data_proc` (with a source table) and `undo_partition_proc`; generated columns are skipped by `_move_columns` by itself | done (0.9.0, `test-partition-data-ignored-columns`): the listed columns are not copied and the destination column takes its default; without the option both tables must still have identical columns (`same columns needed`); the control column, a primary key column and a name found on neither table are refused |
| `p_override_system_value` | none | not planned: no option; `_move_columns` skips generated columns by itself (`test-generated-column`) |
| `p_ignore_infinity` | none | not planned: no `infinity` dates in MySQL |
| `p_lock_wait`, `p_lock_wait_tries`, `p_wait`, `p_quiet`, `p_loop_count` | `lock_wait_timeout`, `lock_retries`, `sleep`, `@partman_quiet`, `batches` | done |
| `p_parent_table`, `p_analyze` of `run_maintenance` | `run_maintenance_table`, `analyze` argument | done |
| numeric control column | not allowed by `RANGE COLUMNS` | not planned: no numeric partition column |
| tablespace per partition | option `partition_data_directory` (`DATA DIRECTORY`) | not planned (MySQL limit, 0.7.0): `TABLESPACE` is refused by MySQL for partitioned tables, `partition_tablespace` is an unknown option |

## 2. Configuration columns

`part_config` in pg_partman has 31 columns. mysql_partman keeps one config table and adds `partition_method`,
`has_pmax`, `time_zone`, lock settings and the subpartition columns.

| pg_partman column | mysql_partman | status |
|---|---|---|
| `parent_table` | `table_schema`, `table_name` | done |
| `control` | `control_column`, `control_type` | done |
| `time_encoder`, `time_decoder` | `time_encoder`, `time_decoder` (0.9.0); see 1.4 | done |
| `partition_interval`, `partition_type`, `premake`, `automatic_maintenance`, `retention`, `retention_schema`, `retention_keep_index`, `epoch`, `date_trunc_interval`, `maintenance_order`, `maintenance_last_run` | same names | done |
| `retention_keep_table` | same name | done, differs: default 1, and the partition is exchanged (`EXCHANGE PARTITION`) into a plain table instead of detached; `detach_before_drop` has no counterpart (see below) |
| `infinite_time_partitions` | same name | done, differs: default 1 here, because an outgrown `pmax` is expensive; the pg_partman default is false |
| `datetime_string` | `datetime_string` | done (0.7.0): a pattern of `%Y %m %d %H %i %s` and `_`, not free text |
| `undo_in_progress` | same | done |
| `async_partitioning_in_progress` | `partition_data_in_progress`, `partition_data_position` | done |
| `ignore_default_data` | none; rows in `pmax` are alerted and repaired (`pmax_repair_max_rows`) | done, differs: no column; rows in `pmax` are alerted by `check_default` and small amounts are split out by maintenance |
| none (beyond pg_partman) | `export_target`, `export_format`, `export_warm_retention` (1.1.0) | done, beyond pg_partman: the cold tier, see section 5 |
| `template_table`, `constraint_cols`, `optimize_constraint`, `constraint_valid`, `inherit_privileges`, `jobmon`, `sub_partition_set_full`, `retention_keep_publication`, `subscription_refresh`, `detach_before_drop`, `maintenance_role` | none | not planned: see scope.md. `subscription_refresh` and `retention_keep_publication` have no MySQL object to act on |

`part_config_sub` (28 columns) has no counterpart table. The subpartition settings are the columns
`sub_partition_method`, `sub_partition_expr` and `sub_partitions` of `part_config` (done, 0.7.0). The `sub_*`
retention, premake, constraint and encoder columns are not planned: subpartitions are HASH/KEY and are created by the
server with each partition. `retention_keep_table = 1` is refused on subpartitioned tables.

## 3. Test parity

Counts here are the files present in this tree, not a claim about pg_partman's current suite.

| pg_partman family | mysql_partman counterpart | gap |
|---|---|---|
| time intervals (daily, monthly, hourly, 100 years, infinite, maintenance order, gap fill, mixed case, generated) | `test-time-*`, `test-interval-100-years`, `test-cov-interval-variants`, `test-cov-calendar-functions`, `test-cov-grid-and-names`, `test-interval-second`, `test-maintenance-order`, `test-mixed-case-names`, `test-generated-column` | none known |
| seconds interval (`test_manual/test-time-30sec`) | `test-interval-second` | none |
| id | `test-id-10`, `-1000000`, `-bigint`, `-offset`, `-gap-fill`, `-list`, `-retention` | none |
| epoch | `test-time-epoch-seconds/milliseconds/microseconds/nanoseconds`, `test-adopt-epoch` | none |
| uuid and text | `test-uuid7`, `test-uuid-variants`, `test-text-time`, `test-gap-fill-text-uuid`, `test-datetime-string`, `test-subpart-text-uuid`, `test-subpart-key-text-uuid` | none |
| sub-partition | `test-subpart-hash`, `-key`, `-adopt`, `-id` | time-in-time and time-in-id: not planned |
| undo | `test-undo-partition-time`, `test-undo-partition-id` | none |
| procedures | `test-partition-data-source-time/id`, `-pmax`, `-resume`, `-order`, `-async`, `test-run-maintenance-proc` | none |
| retention | `test-time-retention-*`, `test-id-retention`, `test-retention-keep-index`, `test-archive-*` | none |
| default-table data | `test-check-default`, `test-pmax-repair`, `test-no-pmax`, `test-partition-data-pmax`, `test-partition-data-stage` | none |
| dump definition | `test-dump-definition` | none |
| cold tier (beyond pg_partman) | `test-cold-*` (6 SQL files), `shell/test-cold-lock.sh`, `shell/test-cold-update.sh`, `shell/test-export-parquet-script.sh` | S3 is tested as text (`dry_run`); a real Aurora S3 export is unverified |
| table conversion (beyond pg_partman) | `test-conv-*` (16 SQL files), `shell/test-conv-*.sh` (5 files) | none known |
| default-table drain, indexes, maintenance and visibility (pinned behavior) | `test-dflt-*` (7), `test-idx-*` (8), `test-mnt-*` (11), `shell/test-dflt-*`, `shell/test-idx-*`, `shell/test-mnt-*` | `tests/pending/test-mnt-tz-datetime-session.sql`: a `DATETIME` table follows the zone of the calling session (documented, not run by `tests/run.sh`) |
| no search path | `test-no-default-schema` | none |
| tablespace | `test-data-directory` | `TABLESPACE`: not planned |
| non-superuser | `shell/test-least-privilege.sh` | not run on real RDS or Aurora: open |
| template, inherit, constraints, publication, privileges, replica identity, row-level security | none | not planned |

Not verified: pg_partman file counts and names beyond those carried over from the 0.6.0 page; they were not
re-counted for this version.

## 4. Open items

| item | status | note |
|---|---|---|
| `dry_run` option for `create_partition`, with gh-ost, pt-online-schema-change and spirit command lines | done | the option is tested (`test-create-partition-dry-run.sql`); the shell quoting of the gh-ost, pt-osc and spirit command lines is tested (`test-dry-run-commands`); the external tools are not installed in CI, so their own behavior is out of scope |
| `spirit` command line (done in 0.9.0: the `spirit` column of the `dry_run` result, MySQL only), `max_lag` pause | done (0.9.0) | `max_threads_running` and `max_history_length` pause on source-side load, in `partition_data_proc` and `undo_partition_proc`; replica lag is visible from the source only under Group Replication (`max_applier_queue`); asynchronous replica lag is covered by the external throttle flag (`throttle_set`, `throttle_clear`, table `part_throttle`), kept on the source and set by a watcher such as `bin/throttle_on_replica_lag.sh`, as gh-ost's throttle flag and freno do; the source itself still cannot read the lag |
| RDS/Aurora restrictions simulation | done (0.9.0) | `tests/replication/rds.sh` (MySQL and MariaDB, one server, 15 assertions): master user without `SUPER`, `log_bin_trust_function_creators=0` gives error 1419 until set, event scheduler `OFF`, definer is the master user, manual maintenance works. A real RDS or Aurora instance is still unverified (checklist in `docs/managed_services.md`) |
| Group Replication live test | done (0.9.0) | `tests/replication/group.sh` (MySQL 8.4, two nodes, single-primary): maintenance on the primary replicates, a secondary skips without error, a primary switch moves maintenance to the new primary, `max_applier_queue` is read from the group member stats and the value read is asserted (30 assertions). Asynchronous source + replica (GTID, `ROW`/`STATEMENT`/`MIXED`) is tested by `tests/replication/run.sh` |
| MariaDB | done | 10.11 and 11.4 run the whole suite in CI and passed locally on 2026-11-13 (175 files, 5030 assertions, 0 failed on each; mysql:8.0.39 also clean); the "experimental" label was dropped in 1.0.0; a few assertions are skipped and a few differences remain, see [mariadb.md](mariadb.md) |
| managed-services checklist on real RDS and Aurora | open (post-1.0.0) | needs a real instance; 1.0.0 ships with the simulated checklist |
| 1.0.0 API freeze | done (1.0.0) | `datetime_string`, `text_format` and `uuid` as a `partition_type` value are frozen; the UUID methods stay labeled experimental; see `docs/api_stability.md` |
| license | done (0.9.0) | Apache-2.0: `LICENSE` and `NOTICE` (credits pg_partman) |
| Hot, warm and cold tiers (beyond pg_partman) | done (1.1.0) | `part_config.export_target`, `export_format`, `export_warm_retention`, table `part_export`, `export_partition`, `export_pending`, `record_export`, `restore_partition`, the cold step of `run_maintenance` and `bin/export_parquet.sh`; `test-cold-*`. pg_partman has no counterpart (it detaches or drops). Server-side export is CSV or text: `INTO OUTFILE S3` on Aurora MySQL, `INTO OUTFILE` on `file:///` (no header); Parquet is written by the client script and registered with `record_export`; nothing is dropped before a verified manifest row with equal counts. `restore_partition` loads the verified export back into an archive table (two calls on MySQL, one on MariaDB; not Parquet). Not covered: a real Aurora S3 run (export or restore), restoring Parquet on the server |
| `convert_cutover` (beyond pg_partman) | done (1.1.0) | day D of a plain-to-partitioned conversion in one call: one atomic `RENAME TABLE` (no `LOCK TABLES`, works on MariaDB), `AUTO_INCREMENT` margin, tail copy, strict verification, `rollback`, `dry_run`; `test-conv-cutover-*`. pg_partman converts with `partition_data_proc` and a manual rename |
| `convert_verify` (beyond pg_partman) | done (1.1.0) | row count and `CRC32` checksum of the plain table against its partitioned copy, with `where`, `checksum_columns` and `strict`; `test-conv-verify-before-swap.sql`, `test-conv-cutover-verify-strict.sql` |
| `dry_run` of `partition_data_proc` and `undo_partition_proc`, a second `partition_data_proc` over a finished copy | done (1.1.0) | the plan is returned and nothing moves; a rerun copies only the new rows; `test-mnt-partition-data-proc-dry-run.sql`, `test-mnt-undo-proc-dry-run.sql`, `test-dflt-drain-dry-run.sql`, `test-conv-rerun-after-done.sql` |
| alert for a partition whose name does not match its bound, `status.event_scheduler` | done (1.1.0) | `test-dflt-misnamed-partition-report.sql`, `test-mnt-scheduler-off-alert.sql`; nothing is renamed |
| `ignored_columns` option of `partition_data_proc` and `undo_partition_proc` (pg_partman `p_ignored_columns`) | done (0.9.0) | not for a pmax drain (no source table), where both sides are the same table; without the option a column on one side only is still an error |

## 5. MySQL-only extras

- `pmax` repair: maintenance finds rows in the catch-all partition and splits it, bounded by `pmax_repair_max_rows`.
- A dry run on every maintenance and data-movement entry point.
- Lock-wait retry and a pre-check for long transactions holding metadata locks (`long_trx_threshold`).
- `max_partitions_per_run` and the 8192 partition limit checks, subpartitions included.
- Read-only server detection (`read_only`, `super_read_only`, `innodb_read_only`).
- Adoption of already partitioned tables, including legacy `TO_DAYS`, `TO_SECONDS`, `YEAR` and `UNIX_TIMESTAMP`
  layouts and subpartitioned tables.
- `RANGE (UNIX_TIMESTAMP())` for `TIMESTAMP` columns with the table time zone stored in `time_zone`.
- Layouts without a catch-all (`pmax: false`) and `LIST COLUMNS` with one partition per id.
- `allow_copy`: offline partitioning of a table that already has rows.
- A persisted, resumable `partition_data_proc` with a `delete_source` mode and an advisory lock.
- Refusal of `EXCHANGE PARTITION` on tables with `INSTANT` columns; archive-table reuse after an interrupted run.
- Tiered storage: archive tables (warm) exported to S3 or a directory (cold) with a verified manifest, dropped only after that (1.1.0).
- Safe table conversion: `convert_verify` and `convert_cutover`, one atomic `RENAME TABLE`, rollback (1.1.0).
- Built-in logging and views (`part_log` with purge, `status`, `partitions`, `part_settings`).
- `bin/create_definer.sql`, `bin/dump_partition.sh`, `bin/upgrade.sh`, a vendored TAP library with simulated time
  (`tap.set_now`), a Docker image matrix and upgrade tests from every release fixture.

## 6. Audit of 2026-11-11

Audit of 2026-11-11 against the current pg_partman `doc/pg_partman.md`, `doc/pg_partman_howto.md`, `README.md` and the
file names in `test/` (public files, read as data). Reviewed: 29 documented objects (functions, procedures, scripts),
about 65 parameters, 26 `part_config` columns and 5 background-worker settings. Everything not in the table below
exists here, in the same or a different form, and is covered by sections 1 to 5. `config_cleanup` and
`run_analyze` are not in the current `pg_partman.md`; they stay tracked in section 1.1.

Rows are ordered by value for a MySQL user, most useful first.

### Still missing

| pg_partman item | what it does | makes sense in MySQL? | effort | pg_partman test as a model |
|---|---|---|---|---|
| `p_time_encoder`, `p_time_decoder` | user functions that turn a text or uuid control value into a time | done in 0.9.0: options `time_encoder` and `time_decoder` name the functions; the fixed sets remain, see [design_time_encoder.md](design_time_encoder.md) | L | `test-custom-encoder.sql`, `test-text-time-daily.sql`, `test-uuid-time-subpart-text-time.sql` |
| time and id subpartitions (`create_sub_parent`, `part_config_sub`) | a second partition level by time or id | no: MySQL allows only HASH and KEY subpartitions | L | `test-id-time-subpart-custom-start.sql`, `test-time-epoch-id-subpart-native.sql` |
| tablespace per partition | places each child in a tablespace | partly: only `DATA DIRECTORY`; MySQL refuses `TABLESPACE` on partitioned tables | - | `test_tablespace/` |
| `stop_sub_partition`, `sub_partition_set_full` | stops creating child sets, speeds up maintenance | no: the server creates subpartitions with each partition | - | none |
| `template_table`, `apply_privileges`, `inherit_privileges`, `reapply_privileges` | copies indexes, grants and options to each child | no: no template tables, partitions share the table definition and grants | - | none |
| `constraint_cols`, `optimize_constraint`, `constraint_valid`, `apply_constraints`, `drop_constraints`, `reapply_constraints_proc` | extra check constraints on old children for pruning | no: MySQL prunes only on the partition key | - | none |
| `inherit_replica_identity` | logical replication identity per child | no: no per-partition replica identity | - | `test-time-replica-identity-full.sql`, `test-time-replica-identity-using-index.sql` |
| `retention_keep_publication`, `subscription_refresh` | logical replication publications and subscriptions | no: MySQL has no publications; replication copies DDL | - | `test_pg17plus/` |
| `p_ignore_infinity` | skips infinity dates | no: MySQL has no `infinity` | - | `test-time-monthly-infinity.sql` |
| `vacuum_maintenance.py` | VACUUM and freeze of cold children | no: no vacuum; `run_analyze` is enough | - | none |

Test names came from one call to the public GitHub contents API for `test/`. Names marked "not confirmed" were chosen
from the family (daily time set), not from reading the file.
