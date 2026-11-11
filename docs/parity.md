# Parity with pg_partman

An item-by-item gap matrix between mysql_partman 0.9.0 (unreleased) and pg_partman, for maintainers deciding what to
build next. User-facing map: [pg_partman_comparison.md](pg_partman_comparison.md). Milestone view:
[scope.md](scope.md). This page is stricter than scope.md: a row says `done` only when the behaviour is listed in the
0.9.0 section of [CHANGELOG.md](../CHANGELOG.md) or an earlier release section, or exists in `sql/` with a test.

Sources: the pg_partman 5.5.0 clone (`doc/pg_partman.md`, `sql/functions`, `sql/procedures`, `sql/tables/tables.sql`,
`test/`) as read for the 0.6.0 version of this page, and this repository (`sql/`, `tests/`, `docs/`, `CHANGELOG.md`).
pg_partman names were not re-checked against a newer pg_partman release; names that are not in the old page are not
listed.

Status values: `done`, `partial` (works with a narrower scope, stated), `in progress`, `open` (not built, wanted),
`not planned` (no MySQL equivalent or decided against, with the reason).

## 1. Functions and procedures

### 1.1 Documented in `doc/pg_partman.md`

| pg_partman | mysql_partman | status |
|---|---|---|
| `create_partition` | `create_partition(table, control, interval, options)` | done |
| `create_parent` | `create_parent(table, control, type, interval, premake)`, wrapper over `create_partition` | done |
| `create_sub_partition` | `create_partition` options `sub_partition_method`, `sub_partition_expr`, `sub_partitions` | done (0.7.0), partial: HASH and KEY only, one level; RANGE or LIST subpartitions do not exist in MySQL |
| `partition_data_time`, `partition_data_id`, `partition_data_proc` | `partition_data_proc(table, source_table, options)` | done (0.6.0), resumable, batches by rows instead of by interval; no `p_analyze` and no interval batching (see Still missing) |
| `partition_data_async` | none | not planned: `partition_data_proc` never hides rows from the table while it copies. The pmax drain has two methods: blocking `REORGANIZE` slices of `batch_size` rows (default), and opt-in `"method": "stage"` (0.8.0), which moves rows through a staging table with row locks only; the rows are out of the table until their partitions exist |
| `create_partition_time`, `create_partition_id` | same names | done |
| `run_maintenance`, `run_maintenance_proc` | `run_maintenance()`, `run_maintenance_table(table, analyze, dry_run)`, `run_maintenance_proc(wait, analyze)` | done |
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
| `drop_partition_time`, `drop_partition_id` | same names, `(table, retention, keep_table, retention_schema, dry_run)` | partial: no `p_keep_index` argument (only the `retention_keep_index` column) and, for time, no `p_reference_timestamp` |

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
| `pg_partman_bgw.dbname`, `.role` | none | not planned: the event lives where the tables are installed and runs as its DEFINER |
| `pg_partman_bgw.jobmon`, `p_jobmon` | `part_log` and views `status`, `partitions` | not planned: logging is built in |

### 1.4 Parameter-level gaps in routines marked done

| pg_partman parameter | mysql_partman | status |
|---|---|---|
| `p_time_encoder`, `p_time_decoder` | options `text_format` (fixed set of 5 formats on `CHAR`/`VARCHAR`), `epoch`, `uuid` (`v1`, `v7`) | partial (0.7.0): arbitrary encoder and decoder functions are not available, a stored function cannot be passed by name |
| `p_control_not_null` | nullable control columns are refused | not planned: MySQL puts NULL in the lowest partition |
| `p_default_table` | option `pmax` | done |
| `p_template_table`, `p_constraint_cols`, `p_jobmon` | none | not planned |
| `p_interval` of one second or more | units `second`, `minute`, `hour`, `day`, `week`, `month`, `year` | done (0.7.0): seconds on `DATETIME` and `TIMESTAMP` |
| `p_order` (`ASC` or `DESC`) of `partition_data_*` | option `order` of `partition_data_proc` | done (0.7.0); `DESC` needs a source table |
| `partition_data` of rows already in the default without a blocking move | option `method` `stage` of `partition_data_proc` (pmax drain through a staging table, row locks only) | done (0.8.0), opt-in; the rows are out of the table until phase `in` |
| `p_ignored_columns`, `p_override_system_value` | `_move_columns` excludes generated columns by itself | done (`test-generated-column`) |
| `p_ignore_infinity` | none | not planned: no `infinity` dates in MySQL |
| `p_lock_wait`, `p_lock_wait_tries`, `p_wait`, `p_quiet`, `p_loop_count` | `lock_wait_timeout`, `lock_retries`, `sleep`, `@partman_quiet`, `batches` | done |
| `p_parent_table`, `p_analyze` of `run_maintenance` | `run_maintenance_table`, `analyze` argument | done |
| numeric control column | not allowed by `RANGE COLUMNS` | not planned: no numeric partition column |
| tablespace per partition | option `partition_data_directory` (`DATA DIRECTORY`) | partial (0.7.0): `TABLESPACE` is refused by MySQL for partitioned tables, `partition_tablespace` is an unknown option |

## 2. Configuration columns

`part_config` in pg_partman has 31 columns. mysql_partman keeps one config table and adds `partition_method`,
`has_pmax`, `time_zone`, lock settings and the subpartition columns.

| pg_partman column | mysql_partman | status |
|---|---|---|
| `parent_table` | `table_schema`, `table_name` | done |
| `control` | `control_column`, `control_type` | done |
| `time_encoder`, `time_decoder` | none; see 1.4 | partial |
| `partition_interval`, `partition_type`, `premake`, `automatic_maintenance`, `retention`, `retention_schema`, `retention_keep_index`, `retention_keep_table`, `epoch`, `infinite_time_partitions` (default 1 here), `date_trunc_interval`, `maintenance_order`, `maintenance_last_run` | same names | done |
| `datetime_string` | `datetime_string` | done (0.7.0): a pattern of `%Y %m %d %H %i %s` and `_`, not free text |
| `undo_in_progress` | same | done |
| `async_partitioning_in_progress` | `partition_data_in_progress`, `partition_data_position` | done |
| `ignore_default_data` | none; rows in `pmax` are alerted and repaired (`pmax_repair_max_rows`) | done, differs |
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
| uuid and text | `test-uuid7`, `test-uuid-variants`, `test-text-time`, `test-datetime-string`, `test-subpart-text-uuid` | only HASH subpartitions are covered on text and uuid columns |
| sub-partition | `test-subpart-hash`, `-key`, `-adopt`, `-id` | time-in-time and time-in-id: not planned |
| undo | `test-undo-partition-time`, `test-undo-partition-id` | none |
| procedures | `test-partition-data-source-time/id`, `-pmax`, `-resume`, `-order`, `test-run-maintenance-proc` | async: not planned |
| retention | `test-time-retention-*`, `test-id-retention`, `test-retention-keep-index`, `test-archive-*` | none |
| default-table data | `test-check-default`, `test-pmax-repair`, `test-no-pmax`, `test-partition-data-pmax`, `test-partition-data-stage` | none |
| dump definition | `test-dump-definition` | none |
| no search path | `test-no-default-schema` | none |
| tablespace | `test-data-directory` | `TABLESPACE`: not planned |
| non-superuser | `shell/test-least-privilege.sh` | not run on real RDS or Aurora: open |
| template, inherit, constraints, publication, privileges, replica identity, row-level security | none | not planned |

Not verified: pg_partman file counts and names beyond those carried over from the 0.6.0 page; they were not
re-counted for this version.

## 4. Open items

| item | status | note |
|---|---|---|
| `dry_run` option for `create_partition`, with gh-ost and pt-online-schema-change command lines | partial | the option is tested (`test-create-partition-dry-run.sql`); the shell quoting of the gh-ost and pt-osc command lines is tested (`test-dry-run-commands`); the tools themselves are not run by CI |
| `spirit` command line, `max_lag` pause | open | `sleep` between batches is the substitute (scope.md) |
| Group Replication live test | open | no live test; scope.md lists the primary check as left for M7 |
| MariaDB | partial | 10.11 and 11.4 run the whole suite in CI (experimental until 1.0.0); a few assertions are skipped and a few differences remain, see [mariadb.md](mariadb.md) |
| managed-services checklist on real RDS and Aurora | open | |
| 1.0.0 API freeze | open | includes the names of the 0.7.0 options (`datetime_string`, `text_format`, `uuid` values) and whether UUID methods stay experimental |
| license | open | no `LICENSE` file |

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
- Built-in logging and views (`part_log` with purge, `status`, `partitions`, `part_settings`).
- `bin/create_definer.sql`, `bin/dump_partition.sh`, `bin/upgrade.sh`, a vendored TAP library with simulated time
  (`tap.set_now`), a Docker image matrix and upgrade tests from every release fixture.

## 6. Audit of 2026-11-11

Audit of 2026-11-11 against the current pg_partman `doc/pg_partman.md`, `doc/pg_partman_howto.md`, `README.md` and the
file names in `test/` (public files, read as data). Reviewed: 29 documented objects (functions, procedures, scripts),
about 65 parameters, 26 `part_config` columns and 5 background-worker settings. Everything not in the table below
exists here, in the same or a different form, and is covered by sections 1 to 5. `partition_data_async`,
`config_cleanup` and `run_analyze` are not in the current `pg_partman.md`; they stay tracked in section 1.1.

Rows are ordered by value for a MySQL user, most useful first.

### Still missing

| pg_partman item | what it does | makes sense in MySQL? | effort | pg_partman test as a model |
|---|---|---|---|---|
| `p_keep_index` of `drop_partition_time` and `drop_partition_id` | per-call override of whether archive tables keep their indexes | yes: the code path exists (`_retention_apply`), only the argument is missing | S | `test-time-daily.sql`, not confirmed |
| `p_reference_timestamp` of `drop_partition_time` | decides "old" against a given time instead of now | yes: useful for dry runs and replays; `tap.set_now` exists for tests | S | `test-time-daily.sql`, not confirmed |
| `p_analyze` of `partition_data_*` | runs ANALYZE when the data move ends | yes: `run_analyze` exists, so it is one call at the end | S | `test-time-daily.sql`, not confirmed |
| `p_batch_interval`, `p_batch_count` of `partition_data_time` and `partition_data_id` | moves data one partition interval per batch | partly: batches are by rows here; an interval option gives one partition per commit | M | `test-time-daily.sql`, `test-id-10.sql` |
| gap fill on text and uuid control columns | creates missing partitions in the middle of a set | partly: unsure that `partition_gap_fill` handles `text_format` and `uuid` tables; no test shows it | M | `test-text-gap-fill.sql`, `test-uuid-gap-fill.sql` |
| `pg_partman_bgw.dbname`, `.role` | which databases and which role the worker uses | partly: the event runs where the tables are installed, as its DEFINER; no helper installs one event per schema | M | `test_bgw/` |
| `p_time_encoder`, `p_time_decoder` | user functions that turn a text or uuid control value into a time | partly: stored functions cannot be passed by name; a fixed set exists | L | `test-text-time-daily.sql`, `test-uuid-time-subpart-text-time.sql` |
| `partition_data_async` | moves data in a separate job | partly: `partition_data_proc` is resumable and shows all rows, `stage` is opt-in | M | `test_procedure/` |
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

### Suggested next five

1. `p_keep_index` on `drop_partition_time` and `drop_partition_id`: pass it to `_retention_apply` as `p_keep_index`;
   NULL keeps the `retention_keep_index` column.
2. `p_reference_timestamp` on `drop_partition_time`: use the value instead of the current time for the cut-off, in
   the table time zone.
3. `analyze` option for `partition_data_proc`: call `run_analyze` on the target table after the last batch.
4. `batch_interval` option for `partition_data_proc`: each batch moves one partition interval of the source, so each
   commit maps to one partition.
5. Gap fill on text and uuid control columns: add a test first; if it fails, build the missing grid from the
   `text_format` and `uuid` helpers.
