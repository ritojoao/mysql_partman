# Parity with pg_partman

This page is an itemised gap matrix between mysql_partman 0.6.0 and pg_partman. It lists every public pg_partman
object, every `part_config` and `part_config_sub` column and every test file, and says what mysql_partman has for
each. It is meant for maintainers deciding what to build next.

Sources read: the pg_partman clone (`doc/pg_partman.md`, `sql/functions`, `sql/procedures`, `sql/tables/tables.sql`,
the file list under `test/`) and this repository at 0.6.0 (`sql/`, `tests/`, `docs/`, `CHANGELOG.md`). The
"in progress" entries refer to work not yet merged: branch `wt-sub` (0.7.0: HASH/KEY subpartitions, tablespace
options), branch `wt-fix` (read-only detection and review fixes) and `docs/mariadb.md` on the MariaDB survey branch.
[scope.md](scope.md) has the milestone view; this page is the item view and is stricter: a row says `done` only when
the behaviour exists in the 0.6.0 tree.

Status values: `done`, `in progress (branch)`, `missing`, `not applicable in MySQL` (with the reason).

## 1. Functions and procedures

### 1.1 Documented in `doc/pg_partman.md` (28 objects)

| pg_partman | mysql_partman | status |
|---|---|---|
| `create_partition` | `create_partition(table, control, interval, options)` | done |
| `create_parent` (alias of `create_partition` in `sql/functions/create_parent.sql`) | `create_parent(table, control, type, interval, premake)`, wrapper over `create_partition` | done |
| `create_sub_partition` | `create_partition` options `sub_partition_method`, `sub_partition_expr`, `sub_partitions` | in progress (wt-sub): HASH and KEY only, one level. RANGE or LIST subpartitions do not exist in MySQL |
| `partition_data_time` | `partition_data_proc(table, source_table, options)` | done (0.6.0), batches by rows instead of by interval |
| `partition_data_id` | `partition_data_proc` | done (0.6.0) |
| `partition_data_proc` | `partition_data_proc` | done (0.6.0), resumable |
| `partition_data_async` | none | not applicable in MySQL: it exists to move rows out of the DEFAULT partition in row batches smaller than an interval; `partition_data_proc` already drains `pmax` in slices of `batch_size` rows |
| `create_partition_time` | `create_partition_time` | done |
| `create_partition_id` | `create_partition_id` | done |
| `run_maintenance` | `run_maintenance()`, `run_maintenance_table(table, analyze, dry_run)` | done |
| `run_maintenance_proc` | `run_maintenance_proc(wait, analyze)` | done |
| `run_analyze` | `run_analyze` | done |
| `check_default` | `check_default(exact_count)`, counts rows in `pmax` | done |
| `show_partitions` | `show_partitions` and view `partitions` | done |
| `show_partition_name` | `show_partition_name` | done |
| `show_partition_info` | `show_partition_info` | done |
| `dump_partitioned_table_definition` | `dump_partitioned_table_definition` | done |
| `partition_gap_fill` | `partition_gap_fill` | done (splits partitions wider than the interval) |
| `apply_constraints` | none | not applicable in MySQL: pruning only uses the partition key, so extra constraints have no effect |
| `drop_constraints` | none | not applicable in MySQL: same reason |
| `reapply_constraints_proc` | none | not applicable in MySQL: same reason |
| `reapply_privileges` | none | not applicable in MySQL: partitions share the table privileges |
| `stop_sub_partition` | none | not applicable in MySQL: subpartitions are created by the server together with each partition |
| `undo_partition` | `undo_partition(table, keep_config)`, blocking `REMOVE PARTITIONING` | done (0.6.0) |
| `undo_partition_proc` | `undo_partition_proc(table, target_table, options)` | done (0.6.0), resumable |
| `config_cleanup` | `config_cleanup` | done |
| `drop_partition_time` | `drop_partition_time` | done |
| `drop_partition_id` | `drop_partition_id` | done |

### 1.2 Other objects under `sql/functions` and `sql/procedures` (15 objects)

| pg_partman file | mysql_partman | status |
|---|---|---|
| `create_sub_parent` | `create_partition` sub_* options (no separate procedure in wt-sub) | in progress (wt-sub) |
| `check_subpartition_limits` | the 8192 limit counts subpartitions in `create_partition`, `status.partitions_left` | in progress (wt-sub); the pg function checks sub bounds against the parent, which HASH/KEY subpartitions do not have |
| `calculate_time_partition_info` | internal `_time_*` helpers, `_time_floor`, `_time_trunc` | done |
| `check_control_type` | `control_type` column and the type checks in `create_partition` | done |
| `check_name_length` | archive names cut to 64 characters with an 8-hex hash | done |
| `partman_safe_obj_name` | `_qi` quoting and `'schema.table'` parsing | done (no test with mixed-case or quoted names, see section 3) |
| `util_uuid7_time` (`uuid7_time_encoder`, `uuid7_time_decoder`) | built-in option `uuid: "v7"` on `BINARY(16)` | done (experimental) |
| `check_subpart_sameconfig` | none | not applicable in MySQL: there is one subpartition definition per table |
| `apply_cluster` | none | not applicable in MySQL: no `CLUSTER`, InnoDB is clustered on the primary key |
| `apply_privileges` | none | not applicable in MySQL: partitions have no privileges of their own |
| `autovacuum_off` | none | not applicable in MySQL: no autovacuum |
| `autovacuum_reset` | none | not applicable in MySQL: no autovacuum |
| `inherit_parent_properties` | none | not applicable in MySQL: no per-child column statistics, partitions share the definition |
| `inherit_replica_identity` | none | not applicable in MySQL: no replica identity |
| `inherit_template_properties` | none | not applicable in MySQL: no template table, no table inheritance |

### 1.3 Scripts and background worker

| pg_partman | mysql_partman | status |
|---|---|---|
| `dump_partition.py` | `bin/dump_partition.sh` (SHA-256, verify, drop only with `--drop`) | done (0.6.0) |
| `check_unique_constraints.py` | `check_unique(table)` | done |
| `vacuum_maintenance.py` | none; `run_analyze` covers the statistics need | not applicable in MySQL: no transaction id freezing |
| background worker (`pg_partman_bgw.interval`, `.analyze`) | event `run_maintenance_event`, settings in `part_settings` | done; no background worker, so the EVENT scheduler is used |
| `pg_partman_bgw.dbname`, `.role` | none | not applicable in MySQL: the event lives in the schema where the tables are installed and runs as its DEFINER |
| `pg_partman_bgw.jobmon`, `p_jobmon` | `part_log` and views `status`, `partitions` | not applicable in MySQL: there is no pg_jobmon, logging is built in |

### 1.4 Counts

Objects in 1.1 and 1.2 (43): done 26, in progress 3, missing 0, not applicable 14. Scripts and worker (1.3, 6 rows):
done 3, not applicable 3.

No whole routine is missing. The gaps are at parameter level and in tests, listed next.

### 1.5 Parameter-level gaps in routines marked done

| pg_partman parameter | mysql_partman | status |
|---|---|---|
| `create_partition` `p_time_encoder`, `p_time_decoder` (text and uuid control columns) | only `BINARY(16)` UUIDv7; `CHAR(36)` and text controls are refused | missing |
| `create_partition` `p_control_not_null` (allow a NULL control column) | nullable control columns are refused | in progress (wt-fix): the refusal is made explicit; allowing NULL is not planned, since MySQL puts NULL in the lowest partition |
| `create_partition` `p_default_table` | option `pmax` | done |
| `create_partition` `p_template_table`, `p_constraint_cols`, `p_jobmon` | none | not applicable in MySQL: see the sections above |
| `create_partition` `p_interval` of 1 second or more (`test_manual/test-time-30sec.sql`) | units `minute`, `hour`, `day`, `week`, `month`, `year` | missing (no seconds) |
| `partition_data_*` `p_order` (`ASC` or `DESC`) | always ascending by primary key | missing |
| `partition_data_*` `p_ignored_columns`, `p_override_system_value` | `_move_columns` excludes generated columns by itself; no test | done in code, no test |
| `partition_data_*` `p_ignore_infinity` | none | not applicable in MySQL: no `infinity` date values |
| `partition_data_*` `p_lock_wait`, `p_lock_wait_tries`, `p_wait`, `p_quiet`, `p_loop_count` | `lock_wait_timeout`, `lock_retries`, `sleep`, `@partman_quiet`, `batches` | done |
| `run_maintenance` `p_parent_table`, `p_analyze` | `run_maintenance_table`, `analyze` argument | done |
| numeric control column (pg17plus `test-id-numeric.sql`) | not allowed by `RANGE COLUMNS` | not applicable in MySQL: no `numeric` partition column |

## 2. Configuration columns

### 2.1 `part_config` (31 columns in `sql/tables/tables.sql`)

| pg_partman column | mysql_partman | status |
|---|---|---|
| `parent_table` | `table_schema`, `table_name` | done |
| `control` | `control_column`, `control_type` | done |
| `time_encoder` | none (`partition_method = range_columns_uuid7` covers UUIDv7 only) | missing |
| `time_decoder` | none | missing |
| `partition_interval` | `partition_interval` | done |
| `partition_type` | `partition_type` (`time`, `id`) and `partition_method` (range, list, epoch, UNIX_TIMESTAMP, TO_DAYS ...) | done |
| `premake` | `premake` | done |
| `automatic_maintenance` | `automatic_maintenance` (TINYINT) | done |
| `template_table` | none | not applicable in MySQL: no template table, partitions share the table definition |
| `retention` | `retention` | done |
| `retention_schema` | `retention_schema` | done |
| `retention_keep_index` | `retention_keep_index` | done |
| `retention_keep_table` | `retention_keep_table` (EXCHANGE into an archive table) | done |
| `epoch` | `epoch` | done |
| `constraint_cols` | none | not applicable in MySQL: pruning only uses the partition key |
| `optimize_constraint` | none | not applicable in MySQL: no extra constraints |
| `infinite_time_partitions` | `infinite_time_partitions` (default 1, pg default is false) | done |
| `datetime_string` | none; names are fixed as `p<YYYYMMDD>` or `p<YYYYMMDD_hhmmss>` | missing (low value) |
| `jobmon` | none | not applicable in MySQL: no pg_jobmon, `part_log` is always on |
| `sub_partition_set_full` | none | not applicable in MySQL: subpartitions are not created by maintenance |
| `undo_in_progress` | `undo_in_progress` | done |
| `inherit_privileges` | none | not applicable in MySQL: partitions have no privileges of their own |
| `constraint_valid` | none | not applicable in MySQL: no extra constraints |
| `ignore_default_data` | none; rows in `pmax` are alerted and repaired (`pmax_repair_max_rows`) | done (differs) |
| `date_trunc_interval` | `date_trunc_interval` | done |
| `maintenance_order` | `maintenance_order` | done |
| `retention_keep_publication` | none | not applicable in MySQL: no publications |
| `maintenance_last_run` | `maintenance_last_run` | done |
| `detach_before_drop` | none | not applicable in MySQL: there is no detach; the choices are `DROP PARTITION` and `EXCHANGE PARTITION` |
| `maintenance_role` | none | not applicable in MySQL: the event runs as its DEFINER, see `bin/create_definer.sql` |
| `async_partitioning_in_progress` | `partition_data_in_progress`, `partition_data_position` | done |

Counts: done 18, missing 3, not applicable 10, in progress 0.

### 2.2 `part_config_sub` (28 columns)

mysql_partman has no second config table. wt-sub keeps the subpartition settings as columns of `part_config`:
`sub_partition_method`, `sub_partition_expr`, `sub_partitions` (plus `partition_tablespace` and
`partition_data_directory`, which pg_partman does not have).

| pg_partman column | mysql_partman | status |
|---|---|---|
| `sub_parent` | the row of the table itself | in progress (wt-sub) |
| `sub_control` | `sub_partition_expr` | in progress (wt-sub) |
| `sub_partition_type` | `sub_partition_method` (`hash`, `key`) | in progress (wt-sub) |
| `sub_partition_interval` | `sub_partitions` (a count, not an interval) | in progress (wt-sub) |
| `sub_time_encoder`, `sub_time_decoder`, `sub_epoch`, `sub_date_trunc_interval` | none | not applicable in MySQL: HASH/KEY subpartitions are not time based |
| `sub_premake`, `sub_infinite_time_partitions`, `sub_automatic_maintenance`, `sub_maintenance_order`, `sub_default_table`, `sub_control_not_null` | none | not applicable in MySQL: the server creates the subpartitions with each partition, there is no sub default and no maintenance of them |
| `sub_retention`, `sub_retention_schema`, `sub_retention_keep_index`, `sub_retention_keep_table`, `sub_retention_keep_publication`, `sub_detach_before_drop` | none | not applicable in MySQL: retention applies to the top partition; wt-sub refuses `retention_keep_table = 1` on subpartitioned tables because `EXCHANGE` fails there |
| `sub_template_table`, `sub_constraint_cols`, `sub_optimize_constraint`, `sub_constraint_valid`, `sub_inherit_privileges`, `sub_jobmon`, `sub_maintenance_role` | none | not applicable in MySQL: same reasons as in 2.1 |

Counts: in progress 4, not applicable 24, done 0, missing 0.

## 3. Test parity

pg_partman has 91 `.sql` test files in the clone (`doc` and `test/README_test.md` excluded): 31 at the top of
`test/`, 6 in `test_bgw`, 15 in `test_manual` (3 plus 4 procedure and 8 RLS files), 1 in `test_no_search_path`,
4 in `test_nonsuperuser`, 5 in `test_pg17plus`, 23 in `test_procedure`, 1 in `test_tablespace` and 5 in
`not_working_yet/test_reindex`. [testing.md](testing.md) says 89; that number is stale.

mysql_partman has 74 `tests/test-*.sql` files and 10 shell scripts in `tests/shell` (84 test programs). wt-sub adds
5 SQL files (`test-subpart-hash`, `-key`, `-adopt`, `-id`, `test-tablespace`); wt-fix changes several existing ones (for example `test-skip-reason`).

Several names in the "Core" and "Procedures" tables of testing.md (`test-time-weekly`, `test-id-100`, `test-*-undo*`,
`test-*-procedure-default-part*`) do not exist in the pg_partman clone. The clone exercises undo and default data
inside the larger files. The mapping below uses file names that exist.

| pg_partman family (files) | mysql_partman counterpart | gap |
|---|---|---|
| time intervals: `test-time-daily`, `-monthly`, `-hourly-trunc`, `-100years`, `-infinite-no-data`, `-monthly-infinity`, `-maintenance-order`, `-gap-fill` (10 incl. `-mixed-case`, `-daily-generated`) | `test-time-daily/weekly/monthly/quarterly/yearly/hourly/10min`, `-custom-2week`, `-custom-3month`, `-date-trunc`, `-start-partition`, `-infinite`, `-boundaries`, `-gap-fill`, `test-maintenance-order` | no 100-year interval test, no mixed-case or quoted names test, no generated control column test |
| `test_manual/test-time-30sec` | none | seconds intervals missing |
| id: `test-id-10`, `-10-offset-5`, `-gap-fill`, `-1-int-list`, `-1-bigint-list` (7 incl. `-template-exclusion`) | `test-id-10`, `-1000000`, `-bigint`, `-offset`, `-gap-fill`, `-list`, `-retention` | none; template exclusion is not applicable |
| epoch: `test-time-epoch-weekly`, `-epoch-milliseconds-weekly` | `test-time-epoch-seconds/milliseconds/microseconds/nanoseconds`, `test-adopt-epoch` | none (broader here) |
| uuid and text: `test-uuid-daily`, `-gap-fill`, `test-text-time-daily`, `-gap-fill` (8 files, 4 of them with subpartitions) | `test-uuid7` | UUIDv7 only; text-encoded time and non-v7 uuid missing |
| sub-partition: `*-subpart-*` (6 files) and `test-time-epoch-id-subpart-native` | `test-subpart-*` in wt-sub (4 files) | in progress (wt-sub). Time-in-time and time-in-id subpartitions are not applicable (MySQL: HASH/KEY only) |
| undo | `test-undo-partition-time`, `test-undo-partition-id` | none |
| procedures (23 in `test_procedure`: source-table 8, async 6, daily 3, weekly 2, epoch-weekly 4) | `test-partition-data-source-time/id`, `-pmax`, `-resume`, `test-run-maintenance-proc`, `shell/test-concurrent-data.sh` | async is not applicable; `p_order` DESC has no test because it has no code |
| retention | `test-time-retention-drop/keep-table/schema`, `test-id-retention`, `test-retention-keep-index`, `test-archive-*` | none |
| template, inherit, constraint, publication, privileges, replica identity (`test-time-replica-identity-full`, `-using-index`, `test-id-template-exclusion`, `test_manual/rls/*` 8 files) | none | not applicable in MySQL: no templates, inheritance, replica identity or row-level security |
| default-table data (pg checks rows in default through the larger files) | `test-check-default`, `test-pmax-repair`, `test-no-pmax`, `test-partition-data-pmax` | none |
| dump definition: `test-dump-definition` | `test-dump-definition`, `shell/test-dump-partition.sh` | none |
| background worker (`test_bgw`, 6 files) | `shell/test-event-scheduler.sh`, `test-settings` | none; schema variants are not applicable (see next row) |
| non-superuser (`test_nonsuperuser`, 4 files; `test_bgw/*nonsuperuser*`, 3) | `shell/test-least-privilege.sh` | none (not run on real RDS or Aurora) |
| `test_no_search_path/test-time-daily_nosearchpath` | none | gap: no test with no default schema selected in the session |
| `test_manual/*public-schema*` (3) | none | not applicable in MySQL: no `public` schema |
| `test_tablespace/test-time-daily-native-tablespace` | `test-tablespace` in wt-sub | in progress (wt-sub) |
| `test_pg17plus`: `*-source-generated*`, `-override`, `-monthly-source-generated` | none (code excludes generated columns, untested) | gap: generated columns test |
| `test_pg17plus`: `test-id-numeric`, `test-time-daily-statistics` | none | not applicable in MySQL |
| `not_working_yet/test_reindex` (5, not run upstream) | none | not applicable in MySQL |

Test-parity gaps that need work: seconds intervals, `p_order`, text/uuid encoders, 100-year interval, mixed-case or
quoted names, generated columns (source and control), no default schema. Items that only exist in mysql_partman are
in section 5.

## 4. Missing items worth building

Ordered by user value, highest first. Size: S is a day or less, M is a few days, L is more than a week.

1. **Merge wt-sub and wt-fix (in progress).** Not new work, but it closes the sub-partition rows, the tablespace test
   and the read-only and Group Replication rows. Size S to merge and run the matrix.

2. **Test the code that exists but has no counterpart test (S).** Generated columns in `partition_data_proc` and as
   the control column (pg: `test-time-daily-generated`, `test_pg17plus/*source-generated*`); mixed-case and
   backtick-quoted schema and table names under `lower_case_table_names` 0 and 1 (pg: `test-time-mixed-case`,
   `test-id-bgw-mixed-case-schema`); a session with no default schema (pg: `test_no_search_path`); a very wide custom
   interval (pg: `test-time-100years`). Each is one `tests/test-*.sql` file using `tap.set_now` and the existing
   fixtures; any bug found goes into `_qi`, `_move_columns` or `_parse_interval`. This is first because it finds
   defects in shipped behaviour.

3. **Text and non-v7 UUID time controls (`time_encoder`, `time_decoder`) (M).** pg_partman has 8 test files for them.
   In MySQL a `VARCHAR` or `CHAR(36)` column can use `RANGE COLUMNS`, and bounds compare as strings, so the encoder
   only has to produce the string bound for a boundary instant. A stored function cannot be called by name from a
   function, but a procedure can `PREPARE` `SELECT enc(ts)`, so the two names go in new `part_config` columns, are
   validated at registration (must be deterministic, round-trip a sample), and `_bound_to_time` and `_time_to_bound`
   call them in the `text` branch. Adoption must read the string bounds back. UUIDv7 stays as the built-in encoder.
   Needs an update script adding two columns.

4. **`partition_data_proc` `order` option (S).** pg_partman `p_order DESC` moves the newest data first. The keyset
   pager already orders by primary key; add `order` to the option whitelist in `_option_keys`, flip the comparison
   and `ORDER BY` in `_batch_range`, and store the direction in `partition_data_position` so a resume keeps it. One
   test file in the style of `test-partition-data-resume`.

5. **Seconds intervals (S).** `test_manual/test-time-30sec` is a manual test in pg_partman. Add `second` to the
   regular expression in `_parse_interval`, to `_time_steps`, `_time_add` and `_time_floor`, and keep the
   `p<YYYYMMDD_hhmmss>` name that already exists. The 8192 limit makes a short interval useful only with a short
   `retention`, so refuse intervals that would give more than a configurable number of partitions per day. Needs
   care with the event interval (the hourly event is too slow).

6. **Configurable partition name format (`datetime_string`) (M).** Names are derived from the bound and read back by
   pattern in `show_partition_name`, `_bound_to_time` and the adopt path, so a free format would need a stored format
   and a parser per format. Offer a small set of formats (for example `p_YYYY_MM`) instead of free text. Low value
   until a user asks.

Not parity items but already on the roadmap in [scope.md](scope.md): generated gh-ost, pt-osc and spirit command
lines, MariaDB support (`docs/mariadb.md`, survey only), `max_lag`.

## 5. MySQL-only extras

Things mysql_partman has that pg_partman does not:

- `pmax` repair: maintenance finds rows in the catch-all partition and splits it, bounded by `pmax_repair_max_rows`.
- A dry run on every maintenance and data-movement entry point (pg_partman has one only in `reapply_constraints_proc`).
- Lock-wait retry (`lock_wait_timeout`, `lock_retries`, `lock_retry_sleep`) and a pre-check for long transactions
  holding metadata locks (`long_trx_threshold`).
- `max_partitions_per_run` and the 8192 partition limit checks, since MySQL has that hard limit.
- Read-only server detection (`read_only`; `super_read_only`, `innodb_read_only` and Group Replication in wt-fix).
- Adoption of already partitioned tables with legacy `TO_DAYS`, `TO_SECONDS`, `YEAR` and `UNIX_TIMESTAMP` layouts.
- `RANGE (UNIX_TIMESTAMP())` for `TIMESTAMP` columns with the table time zone stored in `time_zone`.
- Layouts without a catch-all (`pmax: false`) and `LIST COLUMNS` with one partition per id.
- `allow_copy`: offline partitioning of a table that already has rows, with one `ALTER TABLE ... PARTITION BY`.
- A persisted, resumable `partition_data_proc` with a `delete_source` mode and a `GET_LOCK` against a second run.
- Refusal of `EXCHANGE PARTITION` on tables with `INSTANT` columns; archive-table reuse after an interrupted run.
- Built-in logging and views: `part_log` with purge (`log_retention_days`), views `status` and `partitions`,
  `part_settings` and the session table `partman_result`.
- `bin/create_definer.sql`, a least-privilege owner account with each grant explained.
- A vendored TAP library with simulated time (`tap.set_now`), a Docker image matrix and an upgrade-chain test.
- In wt-sub only: `partition_tablespace` and `partition_data_directory` options, and HASH/KEY subpartitions
  accounted against the 8192 limit.
