# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); older sections keep their original layout.

## 1.3.0 (2026-12-24)

Fixes for cases where 1.2.0 could lose rows or updates, in `undo_partition_proc`, `partition_data_proc`,
`convert_cutover`, `restore_partition` and warm drop. No public routine, parameter or column changes
(see `docs/api_stability.md`). Read [From 1.2.0 to 1.3.0](docs/upgrading.md#from-120-to-130) before you upgrade.

- Fix a possible loss of rows in `undo_partition_proc`: a row committed into a partition just before the partition was dropped was deleted with it. No partition is dropped while rows move now, so the space of the table is freed at the end by `REMOVE PARTITIONING`. A late row is kept and reported with `rows arrived while moving`. Test: `tests/shell/test-fix-undo-late-rows.sh`.
- Fix lost updates in `partition_data_proc` and `undo_partition_proc`: under `READ COMMITTED`, an `UPDATE` committed between the copy and the delete of a batch was thrown away. The rows of a batch are now locked. Test: `tests/shell/test-fix-data-lost-update.sh`.
- Fix `convert_cutover` with columns that are not copied by position: `INVISIBLE` column values are now copied, and generated columns no longer break the tail. A column generated in one table only is refused. Test: `tests/test-fix-cutover-columns.sql`.
- Fix `partition_data_proc`, `undo_partition_proc` and `convert_cutover` in a session with `completion_type` `CHAIN` or `RELEASE`: the run lost its last changes at disconnect, or the session was closed at the first commit. Test: `tests/shell/test-fix-completion-type.sh`.
- Fix `restore_partition` with `replace`: a retried call could drop the saved `<name>_mpmold` table, and an archive table with a name of 64 characters could be destroyed. While `_mpmold` exists, only a `verify` call is accepted. Test: `tests/shell/test-fix-export-restore.sh`.
- Fix `batch_interval` with a string column in the source: `'10'` sorts before `'5'`, so rows were left behind. The call now refuses a control column that is not an integer or decimal (id tables) or `DATE`, `DATETIME` or `TIMESTAMP` (time tables), and a value of an id table that is not a whole number. Test: `tests/test-fix-data-interval-integer.sql`.
- Fix `convert_cutover`: a row deleted from the old table after its copy came back with the swap when its key was among the highest copied ones. The call now stops before the swap, or reports the rows after it. `part_config` is renamed right after the swap, so a crash or a tail that fails leaves it on the live table; the same call again then says that the conversion did not finish. A leftover `part_config` row under the other name is refused before the swap. Test: `tests/test-fix-cutover-deleted-after-copy.sql`.
- Fix `restore_partition` with `verify`: on a table that no restore had created, a row count that differed dropped the table. Only a table marked `[partman:pending]` is accepted. Test: `tests/shell/test-fix-export-restore.sh`.
- Fix the warm drop of a partition that came back after its export: the second archive table was dropped when its row count matched the old manifest. It is now marked `[partman:unexported]` and kept, with an alert. Test: `tests/shell/test-fix-export-restore.sh`.
- Fix `batch_interval` with a source value past the signed `BIGINT` range: the copy never ended. The call now refuses it before it starts. Test: `tests/test-fix-data-interval-integer.sql`.
- Fix `create_partition` on MariaDB: a `TIMESTAMP` partition whose lower bound is before the epoch was left out. Test: `tests/test-fix-create-timestamp-range.sql`.
- Security: custom time encoders and decoders must be `SQL SECURITY DEFINER`, checked at registration and before every call. An `INVOKER` function ran with the rights of the routine owner. Test: `tests/shell/test-fix-create-codec-invoker.sh`.
- Security: table names in the schemas `mysql`, `sys`, `partman`, `information_schema` and `performance_schema` are refused. Test: `tests/test-fix-definer-reserved-schema.sql`.
- Security: `bin/create_definer.sql` stops before `CREATE USER` while the password is empty or starts with `CHANGE_ME`. Test: `tests/shell/test-fix-definer-placeholder.sh`.
- Security: `EXECUTE` on `partman` is documented as administrator access. Application accounts get only `SELECT` on the views.
- Fix `convert_cutover`: binary primary keys no longer skip the tail or verify zero rows; a row with a low key is carried when the first primary key column is not `AUTO_INCREMENT`; a row deleted from the live table after the swap is not inserted again; `batch_size` bounds the tail batches; the `AUTO_INCREMENT` counter is raised before every `RENAME` attempt and an id collision fails the call; `part_config` follows the live table when a check after the `RENAME` fails. Tests: `tests/shell/test-fix-cutover-binary-key.sh`, `-counter.sh`, `-tail-delete.sh`, `tests/test-fix-cutover-composite-tail.sql`, `tests/test-fix-cutover-config.sql`.
- Fix `partition_data_proc`: a stage drain that fails before moving a row drops the empty staging table it created; a drain interrupted after dropping the staging table finishes on the next run; a rerun over a finished copy that stops early keeps skipping existing keys; `dry_run` on MySQL reads current statistics; `staging table not found` says how to clear the drain. Tests: `tests/test-fix-data-stage-recovery.sql`, `-rerun-stop.sql`, `-dryrun-stats.sql`.
- Fix `dump_partitioned_table_definition` for `KEY` subpartition columns of tables created under `ANSI_QUOTES`. Test: `tests/test-fix-data-dump-key-quotes.sql`.
- Fix `undo_partition_proc`: an unfinished run resumes when the table is already unpartitioned, and the dry run counts every subpartition. Tests: `tests/test-fix-undo-resume.sql`, `tests/test-fix-undo-subpart-estimate.sql`.
- Fix export of tables with `INVISIBLE` columns: `export_partition` and `export_pending` refuse them, warm drop keeps them and restore does not replace them. Test: `tests/test-fix-export-invisible.sql`.
- Fix the cold tier: an export of the live partition no longer stops the later export of the archive table; `export_pending` skips, and `export_partition` refuses, a table created by `restore_partition`; warm drop no longer drops a restored table; `export_pending` caps `schema_lock_wait` at 3600 seconds. Tests: `tests/test-fix-export-pending.sql`, `tests/shell/test-fix-export-restore.sh`.
- The cold tier no longer reads the columns of the whole archive schema once per archive table.
- Fix manual drops: `drop_partition`, `drop_partition_time` and `drop_partition_id` work with `sql_require_primary_key = ON`, list only their own statements, raise the first error and raise when `INSTANT` columns block the `EXCHANGE`. An id table whose highest value is more than `max_partitions_per_run` partitions ahead is refused. A real run refuses while a long transaction holds a metadata lock on the table. Test: `tests/test-fix-retention-manual.sql`.
- Fix retention with an archive table: a partition that received rows after the `EXCHANGE` is not dropped; a lock wait timeout leaves the later partitions for the next run; `retention_keep_index = 0` keeps an index for the `AUTO_INCREMENT` column instead of failing with error 1075; the error for a non-empty archive table says to rename it. Test: `tests/shell/test-fix-retention-sessions.sh`.
- Fix the long-transaction guard of maintenance and of the manual drops: the age of a blocking transaction was computed in the session time zone, so the guard could miss a blocker or skip idle tables. It is now computed in the server time zone. Test: `tests/shell/test-fix-maintain-long-trx-tz.sh`.
- Fix maintenance: a text value that does not parse no longer stops premake on a `range_columns_text` table; `LIST COLUMNS` tables analyze the previous partition; the 8192 alert says to set retention or drop old partitions. Tests: `tests/test-fix-maintain-pmax-text.sql`, `tests/test-fix-maintain-list-analyze.sql`.
- Fix `check_default` after `undo_partition` with the configuration kept. Test: `tests/test-fix-maintain-check-default-undo.sql`.
- Fix `run_analyze` on a read-only server or a non-primary Group Replication member: with `skip_read_only` on, no `ANALYZE TABLE` runs. Test: `tests/shell/test-fix-maintain-analyze-read-only.sh`.
- Fix `partman.status.premade`: it uses the `time_zone` of the table, and an id table with rows in `pmax` shows 0. Test: `tests/test-fix-maintain-status.sql`.
- Add the setting `raise_on_error` (off by default): a maintenance run raises when a table failed. Test: `tests/test-fix-maintain-raise-on-error.sql`.
- Fix `create_partition`: it refuses options that are not valid JSON, a table that is not InnoDB, a smallest or largest control value that does not decode to a time, and a primary or unique key that lacks the control or subpartitioning column, also with `dry_run`. Tests: `tests/test-fix-create-checks.sql`, `tests/shell/test-fix-create-sql-mode.sh`.
- Fix `TIMESTAMP` bounds past the range of `UNIX_TIMESTAMP` on MariaDB: they are refused instead of left out. Test: `tests/test-fix-create-timestamp-range.sql`.
- Fix `create_partition_time`, `create_partition_id` and `partition_gap_fill`: they check for long transactions before the `ALTER`. When a later statement of 400 partitions fails, the error says how many partitions were kept, and a new call continues. Tests: `tests/shell/test-fix-create-long-trx.sh`, `tests/test-fix-create-batches.sql`.
- Fix the scripts in `bin/`: `export_parquet.sh` quotes the DuckDB connection values and redacts the password from errors; `throttle_on_replica_lag.sh` limits each client call (`--query-timeout`, default 20 s), reads named channels on MariaDB and accepts `--option=value`; `upgrade.sh` works from a clone without `--dist`, uses `$MYSQL`, runs on Bash 3.2 when already at the target version and can be run again after a partial failure. Tests: `tests/shell/test-fix-shell-parquet.sh`, `-throttle.sh`, `-upgrade.sh`.
- Fix `tests/lint.sh` on macOS by reading SQL paths without `mapfile`, which Bash 3.2 lacks.
- `partman.status` read `TABLE_ROWS` of every partition of every managed table, although a time table reports only the rows of `pmax`. MySQL 8 computes the InnoDB statistics of each partition whose `TABLE_ROWS` a query reads (one table open per partition), so a read of the view cost time that grows with the number of partitions: on mysql:8.4.13 one read of the view took a median of 94 ms with 1001 partitions and 2.8 s with 5001. The view now reads `TABLE_ROWS` for `pmax` only on a time table; an id table still reads it for every partition, because `premade` counts the partitions after the last one that holds rows. Same columns and values; the same reads take 44 ms and 0.6 s. Test: `tests/test-mnt-status-stats.sql`.
- `create_partition` adopted nothing on MySQL when the table had been created with `ANSI_QUOTES` in `sql_mode`: `information_schema.PARTITIONS` keeps the identifier in double quotes (`"col"`), only backticks were removed before the layout check, and the call failed with `found RANGE COLUMNS; need RANGE COLUMNS(col) ...`. The same happened when `undo_partition` or a conversion rollback left such a table to be adopted again. Double quotes are now removed too. Test: `tests/test-adopt-ansi-quotes.sql`.
- Upgrade: no table changed and the only new object is the internal procedure `_convert_gone`, so install the new install file over the old one (`bin/upgrade.sh` does it).
- Upgrade: the owner account of `bin/create_definer.sql` needs `TRIGGER`. Run the script again; with per-schema grants add `TRIGGER` to each grant.
- Upgrade: `INVOKER` time encoders and decoders make maintenance of their table fail until you recreate them as `DEFINER`.
- Upgrade: a `part_config` row for a table in a reserved schema is refused by every procedure that takes the table name. Remove it with `DELETE FROM partman.part_config`.
- Upgrade: `bin/export_parquet.sh` now names the file `<schema>.<table>_<partition>.parquet`, so tables with the same name in two schemas no longer overwrite each other. Older files keep their name.
- The release bundle includes `LICENSE` and `NOTICE`, and `build.sh` fails when a file in `sql/tables` is not listed. Test: `tests/shell/test-fix-shell-build.sh`.
- Docs: tiered storage examples filter `part_config` by `table_schema` and `table_name`; the cron check of `docs/monitoring.md` fails on alerts and on `part_log` errors that belong to no table, with the new metric `partman_global_alerts_24h` and two alert rules; `docs/troubleshooting.md` explains how to finish a conversion after a crashed cutover; corrected texts in `docs/architecture.md`, the reference and the TLS note for Parquet.
- Examples: 05 lists tables behind on premake; the new example 06 converts a table with `convert_cutover` and rolls it back.
- Tests: the upgrade test from 1.0.0 runs from a committed fixture on checkouts without tags, and `tests/run-local.sh` warns that the shell tests drop more schemas, manage users and use `SET GLOBAL`. Tests: `tests/shell/test-fix-shell-cold-fixture.sh`, `tests/shell/test-fix-docs-queries.sh`, `tests/shell/test-fix-docs-cutover-recovery.sh`.

## 1.2.0 (2026-12-08)

Additive only (see `docs/api_stability.md`).

- Option `time_zone` of `create_partition` for `DATE` and `DATETIME` tables (opt-in, no schema change): it is stored in `part_config.time_zone`, the initial partitions use "now" in that zone and maintenance switches the session to it (`_tz_enter`), so the event scheduler, a cron session and a manual call in other zones lay out the same partitions. The server must accept the zone, else `partman: unknown time_zone ...` and nothing is created; refused for `TIMESTAMP` and other column types. Without the option (NULL) a table still follows the session of each call, as before. `dump_partitioned_table_definition` writes the option. `tests/test-mnt-datetime-time-zone.sql` replaces the pending test.
- Crash tests: five shell files `test-crash-*.sh` kill the server with `SIGKILL` during `run_maintenance`, `partition_data_proc`, `convert_cutover`, `export_partition` and `restore_partition` (MariaDB), restart it and run the same call again; no row is lost. The states a DBA may find and how to recover are in `docs/troubleshooting.md` ("Server crash during an operation"). No SQL change.
- Tooling, no SQL change: `tests/lint.sh` no longer flags `DEFINER` inside comments and string literals (`maintenance_event_definition` builds that text), `bin/dump_partition.sh` reads `mysqldump --version` before `grep` (with `pipefail` the pipe could fail), shellcheck 0.9 to 0.12 report nothing at warning level. README: install command points at 1.2.0, the tested images and test file counts match the CI matrix, and a short list of alternatives.
- `bin/throttle_on_replica_lag.sh` reads the replica status with `--vertical` instead of `\G`: the MySQL 26.10 client refuses `\G` inside `-e`, so the script reported every replica as unreachable with that client. Tests: the container memory of `tests/run.sh` is 2g by default (`MPM_MEMORY`; with 900m MySQL 8.4 and later were OOM killed), the replication test reads the status the same way, and the concurrent-writes conversion test waits 2 s before its RENAME (a same-second duplicate made it flaky).

## 1.1.0 (2026-11-14)

Every change is an addition (see `docs/api_stability.md`, "Additions in 1.1.0"); no 1.0.0 call changes.

- Cold tier (hot, warm and cold storage; `docs/tiered_storage.md`, `docs/design_tiered_storage.md`). New routines `export_partition(p_table, p_partition, p_options)`, `export_pending(p_table)` and `record_export(p_table, p_partition, p_options)`; new table `part_export`, the manifest (one row per partition and format, status `exported`, `verified` or `failed`); three trailing columns in `part_config`: `export_target`, `export_format` (default `csv`) and `export_warm_retention`; new `part_log` actions `export` and `export_drop`. `export_partition` writes with `SELECT ... INTO OUTFILE S3` on Aurora MySQL (`FORMAT CSV HEADER` or `FORMAT TEXT`) or `SELECT ... INTO OUTFILE` on a `file:///` target (no header), counts the rows before and after and never drops anything; `overwrite` replaces the manifest row, and adds `OVERWRITE ON` only on S3. `run_maintenance` exports the archive tables after retention and drops an archive table only when its manifest row is `verified` with equal counts, older than `export_warm_retention`, and the table still has the manifest's row count; a failure is logged and does not stop the other tables.
- `restore_partition(p_table, p_partition, p_options)`: the way back from the cold tier (`docs/tiered_storage.md`). It loads the `verified` export of a partition into the archive table `<table>_<partition>` (created like the managed table without partitioning, in `restore_schema`, else `retention_schema`, else the table's schema) and compares the count with the manifest; on a difference or a server error it drops the table it created and fails. Options `target`, `restore_schema`, `replace`, `allow_live`, `dry_run`, `verify`. MariaDB loads inside the call; MySQL refuses `LOAD DATA` inside a routine (error 1295), so the first call returns the statement (`part_log` status `skip`) and a second call with `{"verify": true}` counts. Parquet is not restored by the server; the Aurora S3 statement was only checked with `dry_run`. New `part_log` action `restore`.
- `bin/export_parquet.sh`: reads an archive table through DuckDB, writes Parquet to S3 or a local path and calls `record_export`. Refuses `--password`; `--dry-run` prints the plan. Verified against a real DuckDB 2.0.0 (mysql extension) and mysql:8.4 and mariadb:11.4 with `tests/shell/test-export-parquet-real.sh`.
- Safe table conversion (`docs/migrate_to_partman.md`). New routines `convert_verify(p_source, p_new, p_options)` (row count and `CRC32` checksum of a plain table against its partitioned copy; options `checksum`, `checksum_columns`, `where`, `strict`) and `convert_cutover(p_table, p_new, p_options)` (validation, `AUTO_INCREMENT` margin, one atomic `RENAME TABLE` with no `LOCK TABLES`, tail copy, strict verification, `part_config` row renamed; options `dry_run`, `pre_verify`, `auto_increment_margin`, `batch_size`, `lock_wait_timeout`, `old_name`, `rollback`, `copy_back`). New `part_log` actions `convert_verify` and `convert_cutover`.
- `dry_run` option for `partition_data_proc` and `undo_partition_proc`: the plan is returned in `partman_result`, nothing moves, no marker is set, one `dry_run` row is logged.
- `partition_data_proc` over a source it already finished no longer raises a duplicate key error: when the target holds the first row of the source and the source keeps its rows, only the new rows are copied.
- The view `partman.status` has a last column, `event_scheduler` (`ON`, `OFF` or `DISABLED`).
- `run_maintenance` logs one `maintenance` alert when the name of a `time` partition does not match its lower bound (a hand made `REORGANIZE PARTITION`); nothing is renamed.
- `updates/mysql_partman--1.0.0--1.1.0.sql` adds the three `part_config` columns, creates `part_export` and rewords the comment of `part_log.action`; the install file refuses the 1.0.0 layout until it is applied. Install `dist/mysql_partman--1.1.0.sql` after it.
- Tests: 48 new SQL files (`test-cold-*`, `test-conv-*`, `test-dflt-*`, `test-idx-*`, `test-mnt-*`) and 13 new shell files (the same families, `test-cold-update.sh` for the 1.0.0 to 1.1.0 step and `test-export-parquet-script.sh` for the script); 237 files in all. `tests/pending/` is empty. `tests/test-api-surface.sql` pins the new routines, `part_export` and the new columns; `docs/testing.md` names every file.
- Docs: the reference (`docs/mysql_partman.md`), `docs/log_and_errors.md`, `docs/api_stability.md`, `docs/parity.md`, `docs/scope.md`, `docs/pg_partman_comparison.md`, `docs/upgrading.md` and the README cover the above. The previous dist is kept in `tests/fixtures/mysql_partman--1.0.0.sql` and `dist/mysql_partman--1.0.0.sql` is the released file of `v1.0.0`.
- Not part of 1.1.0: a real Aurora S3 export or restore (the statements are checked with `dry_run` only) and server-side Parquet (the server cannot write it; use `bin/export_parquet.sh`).
- Test matrix: `mysql:latest` is now MySQL 26.10, where `MD5()` and `SHA1()` no longer exist and plain `EXPLAIN` prints a tree. The product uses neither function and passes on it; the tests use `SHA2()` and `EXPLAIN FORMAT=TRADITIONAL`. MariaDB 10.11 does not prune `DATE(col) = const`, MariaDB 11.4 does (`docs/best_practices.md`).

## 1.0.0 (2026-11-13)

- Public API frozen (see `docs/api_stability.md`): the objects, parameters and columns listed there change only in a major release. `datetime_string`, `text_format` and `uuid` as a `partition_type` value are part of the freeze; the UUID methods stay labeled experimental.
- MariaDB 10.11 and 11.4 are no longer labeled experimental: the whole suite passes on both images.
- `updates/mysql_partman--0.9.0--1.0.0.sql` changes no table (it is `DO 0;`); install `dist/mysql_partman--1.0.0.sql` over 0.9.0.
- Upgrade tests cover the 0.9.0 to 1.0.0 step, in the layout test and in the functional test (new fixture `tests/fixtures/mysql_partman--0.9.0.sql`).
- Not part of 1.0.0: the managed-services checklist on a real RDS or Aurora instance (the simulated one ships); it stays open in `docs/parity.md`.

## 0.9.0 (2026-11-13)

- License: Apache-2.0. Added `LICENSE` and `NOTICE`; the README, `docs/parity.md` and `docs/release.md` no longer say "all rights reserved".

- Maintenance reads `information_schema.PARTITIONS` less: retention on a time table reuses the bounds decoded for premake when premake created nothing, and on an id table the analyze step and retention each read it once. No change in behaviour; no SQL test was added (existing retention and analyze tests cover it).
- Premake encodes each partition bound once: the upper bound of one step is reused as the lower bound of the next, in maintenance and in `create_until` chunks. This halves the calls of `_encode_time` (and of a custom encoder function) per run. A dry run no longer decodes the partition layout again after the simulated premake. No change in behaviour; no SQL test was added (existing premake and dry-run tests cover it).

Two new tables, `part_async_queue` and `part_throttle`, and two new columns in `part_config`, `time_encoder` and `time_decoder` (see below). `updates/mysql_partman--0.8.0--0.9.0.sql` changes three column comments, adds the two columns, creates both tables, adds the settings `test_hooks` and `schema_lock_wait`, rewords the descriptions of the settings `analyze`, `maintenance_wait` and `default_premake`, and adds the index `ix_config_run` on `part_log` (see below; it refuses to run twice and refuses a server older than MySQL 8.0 or MariaDB 10.11), and
`dist/mysql_partman--0.9.0.sql` installs over 0.8.0 after it (the install refuses a `part_config` without the new columns). The routine count is 92 (new: `_spirit_cmd`, `drop_partition`, `_load_check`, `_load_wait`, `maintenance_event_definition`, `run_maintenance_schema`, `_decode_bounds`, `_encode_time`, `_decode_value`, `partition_data_async`, `partition_data_async_cancel`, `partition_data_async_run`, `_async_worker`, `_throttle_reason`, `throttle_set`, `throttle_clear`, `throttle_status`, `_test_hooks_on`, `_encode_time_by`, `_decode_value_by`, `_check_time_codec`, `_check_custom_bounds`, `_bin_bound_hex`).

### Fixed

- `drop_partition_time` and `drop_partition_id` refuse a `p_dry_run` other than 0, 1 or NULL with `partman: dry_run must be 0, 1 or NULL`. Before, 2 or 5 ran as a dry run and hid a real drop. Test: `test-drop-partition-args.sql`.
- Two `create_parent` errors lost their tail because `_fail` cuts a message at 128 characters. The epoch capacity error is now `option epoch: <unit> needs a wider column than <type> (value <need>)`, and the layout error starts with the finding: `found <method>; need RANGE COLUMNS(<col>) or RANGE (TO_DAYS|TO_SECONDS|YEAR|UNIX_TIMESTAMP)`, with the column cut to 20 characters. Both stay under 128 characters at worst case. The text of both messages changed, so code that matches the old text must change. Tests `test-create-partition-options.sql`, `test-adopt-epoch.sql`, `test-adopt-to-days.sql`, `test-adopt-unix-timestamp.sql` and `test-migrate-zabbix.sql` match the new text; the new static test `test-fail-message-length.sh` (3 assertions) fails when a `_fail` message can pass 128 characters. The routine comes with the install file; the update script needs no change.
- The install guard for the missing `part_log` index `ix_config_run` now names the table that is incomplete: `partman: part_log has an older layout (index ix_config_run missing); finish updates/mysql_partman--0.8.0--0.9.0.sql`. Before, it reused the `part_config` text. `test-upgrade.sh` matches the new text. The update script has no copy of this guard (it creates the index), so it needs no change.
- The dist install now also refuses a database where `part_log` lacks the index `ix_config_run` (the 0.8.0--0.9.0 update stopped before its last step), (message in the entry above). Before, it passed the guard and left the status view without the index. Run the update again, then the install. Test `test-upgrade.sh` (now 164 assertions). The update script only has a new header sentence.
- Scheduled maintenance takes the lock `partman_data_<id>` (0 s) for each table, after the in-progress flag check. When `partition_data_proc` or `undo_partition_proc` holds it, the table is skipped with a `skipped` row (`table skipped: partition_data_proc or undo_partition_proc is running; will retry on the next run`) and `maintenance_last_run` is untouched; before, a run could change the table while a copy was reading `pmax`. A dry run only tests `IS_FREE_LOCK`. Test `test-concurrent-data.sh` (now 14 assertions). The routine comes with the install file; the update script needs no change.
- `config_cleanup`, `undo_partition` and `undo_partition_proc` set a pending or running `part_async_queue` job of the table `cancelled` (message `table no longer managed`) before they delete the `part_config` row; before, the job failed on the next tick or drained `pmax` of a table registered again. Test `test-async-config-removed.sql` (8 assertions). The routines come with the install file; the update script needs no change.
- `partition_data_async` refuses a table with `undo_in_progress` at once (`undo_partition_proc has not finished on this table`) instead of queueing a job that fails. Test `test-partition-data-async` (now 60 assertions).
- `check_default` deallocates its prepared statement when an error propagates or an `EXECUTE` fails, so no `partman_q` is left in the caller's session. Test `test-check-default-errors.sql` (4 assertions).
- `drop_partition_time`, `drop_partition_id`, `drop_partition`, `partition_gap_fill` and `create_partition_time`/`create_partition_id` now take `partman_data_<id>` (real runs) and refuse a table where `partition_data_proc` or `undo_partition_proc` is unfinished, like `undo_partition` and maintenance do; a dry run of the first four refuses it too. Test `test-drop-partition-in-progress.sql` (15 assertions).
- `pmax_repair_max_rows` above 2^63-2 behaves as 2^63-2: the row-limit probe of maintenance, `partition_gap_fill` and `create_partition_*` no longer overflows (error 1690).
- `partition_data_async_cancel` on a table that left `part_config` now logs a message that names the table (`test-async-cancel-unmanaged.sql`, 3 assertions).
- `undo_partition` (`p_keep_config`), `check_default` (`p_exact_count`), `run_maintenance_table` and `partition_gap_fill` (`p_dry_run`) now refuse a flag other than 0, 1 or NULL with `partman: <name> must be 0, 1 or NULL`, before any lock or DDL. Before, `undo_partition(t, 2)` deleted the `part_config` row after the irreversible `REMOVE PARTITIONING`. `p_dry_run` is now TINYINT. The docs also state what `default_premake` = 0 does. Tests: `test-api-surface` (now 48). The routines come with the install file; the update script needs no change.
- A failed `part_log` purge at the end of a run is now logged as a `maintenance` `alert` (`part_log purge failed: errno <n>: <message>`) instead of being ignored; the run still does not fail. `_fail` with a NULL message raises `partman: unspecified error` instead of a NULL MESSAGE_TEXT error. The docs now say that the caller of a failed `partition_data_proc` or `undo_partition_proc` batch gets the text cut at 128 characters, with the full text in `part_log`. Tests: `test-log-purge` (now 20 assertions), `test-cov-exec-log` (now 31). The routines come with the install file; the update script needs no change.

### Added

- A dry run of `run_maintenance` now also lists a table skipped because `partition_data_proc` or `undo_partition_proc` has not finished (`skipped` rows were left out of the result set). `_drop_partition` treats a NULL `p_dry_run` as a real run and takes the lock `partman.maintenance` (it ran without the lock). `_batch_range` refuses a batch size below 1 or NULL with `partman: batch size must be at least 1` instead of a syntax error. Tests: `test-run-maintenance-dry-run` (6 assertions), `test-drop-partition` (5), `test-batch-range` (6), `shell/test-dry-run-resultset.sh` (16). The routines come with the install file; the update script needs no change.
- `partition_data_proc`, `undo_partition_proc` and `_async_worker` now log the server error number: the `error` row in `part_log` (and the queue message) reads `errno <n>: <server message>`, and the caller's `batch failed, rolled back:` error carries it too, so a 1205 or 1213 can be found with one grep. `partman: ` errors are unchanged. Tests: `test-partition-data-resume` (39 assertions), `test-partition-data-stage` (81 assertions).
- The install guard (and the guard of `updates/mysql_partman--0.8.0--0.9.0.sql`) refuses a session `sql_mode` with `ORACLE` or `NO_BACKSLASH_ESCAPES`: `partman: install needs a sql_mode without ORACLE and NO_BACKSLASH_ESCAPES`.
- docs/mariadb.md states that the version guard is a lower bound only and that the tested versions are those of the CI matrix; the test file counts there are corrected and checked by `tests/shell/test-docs-reference-complete.sh`.
- `partition_data_proc` and `undo_partition_proc` option `ignored_columns` (the equivalent of pg_partman's `p_ignored_columns`): a JSON array of column names that are not copied, so a column that exists on one table only no longer stops the move (`same columns needed`) and the destination column takes its default. A name found on neither table, the control column and a primary key column are refused; `partition_data_proc` needs a source table for it. Without the option nothing changes. `_move_columns` has a new `p_ignored` parameter and `_option_keys` takes a longer key list (400 characters). Test: `test-partition-data-ignored-columns` (23 assertions). The routines come with the install file; the update script needs no change.
- The install refuses an unsupported server: `_guard()` signals `partman: requires MySQL 8.0+ or MariaDB 10.11+` on MySQL below 8.0 and MariaDB below 10.11, before any object is created. No test: it needs an unsupported server.
- `shell/test-docs-error-reference.sh` (3 TAP assertions, static, no server): every `_fail` and `SIGNAL` message in `sql/` is in `docs/log_and_errors.md`. The doc now lists the custom time encoder messages, the `ignored_columns` messages and the five columns of the install guard.
- `shell/test-docs-reference-complete.sh` also checks that `docs/testing.md` names every test file (10 assertions, the last one checks the server version guard of the 0.8.0 to 0.9.0 update script); the seven files it did not name are now in the inventory.
- `lock_retries` is capped at 100 and `lock_retry_sleep` at 3600 s in `_exec`, and the table's `lock_wait_timeout` is clamped to 1..3600 wherever it is read (`GET_LOCK` waits of `partition_gap_fill`, the manual drops, `undo_partition` and `config_cleanup`, and `SESSION lock_wait_timeout` in maintenance and `_create_partition`), so a typo cannot stall a run for years. `_exec` now also deallocates its prepared statement when the DDL fails. Test: `test-exec-retry-cap.sql` (8 assertions).
- `maintenance_wait` and the `p_wait` argument of `run_maintenance_proc` are capped at 3600 s (a larger value counts as 3600), so a typo cannot hold `partman.maintenance` for days. `_exec` sets `p_msg` to NULL at the start of every attempt, so it is NULL whenever `p_ok` is true. Tests: `shell/test-schema-lock-wait.sh` (16 assertions), `test-cov-exec-log.sql` (30 assertions).
- Setting `default_premake` is now validated like the `premake` option: a whole number is capped at 8000, a negative or non-numeric value counts as 4. Setting `log_retention_days` accepts 0 to 36500; a negative or non-numeric value used to stop the purge silently, now it keeps everything and writes one `alert` row in `part_log`. A `log_retention_days` value of 7 or more digits used to count as 0; it now counts as 36500, as documented. Tests: `test-cov-plain-helpers.sql` (43 assertions), `test-log-purge.sql` (18 assertions).
- `create_parent` on MariaDB now finds a system-versioned table (`TABLE_TYPE` is `SYSTEM VERSIONED`, not `BASE TABLE`) and refuses it with the SYSTEM_TIME message instead of "table not found".
- Setting `schema_lock_wait` (default `60`): the seconds `run_maintenance_schema` and the per-schema events wait for `partman.maintenance` while another run holds it, before they log `skip`. It was a fixed 60 s; 0 skips at once, a value that is not a whole number counts as 60, and a value above 3600 counts as 3600. The 0.8.0 to 0.9.0 update adds the row. Tests: `shell/test-schema-lock-wait.sh` (14 assertions); `test-install.sql` counts 7 settings.
- Custom time encoder, the equivalent of pg_partman's `time_encoder` and `time_decoder`: `create_partition` options `time_encoder` and `time_decoder` name two user functions (`'schema.function'`) that turn an instant into the value of the control column and back, so tables keyed by a ULID, a snowflake id or any other time-ordered value are partitioned by time (partition method `range_columns_custom`, an integer or CHAR/VARCHAR column). They go together and exclude `text_format`, `epoch` and `uuid`. At create time the pair is checked: each exists as a function, is `DETERMINISTIC` and takes one parameter, the encoder returns an integer or text of at most 38 characters from `0-9 A-Z a-z _ . : -`, the bounds are strictly increasing on five fixed instants and the decoder returns the instant the encoder was given, and each sampled value fits the control column (text length, integer range of the type; `time_encoder value does not fit the column`). An adopted table must have bounds that the encoder reproduces. Instants are UTC, whole seconds. New columns `part_config.time_encoder` and `part_config.time_decoder`; the dump writes both options. The views `partitions` and `status` cannot call a user function: `partitions` shows the stored bounds and `status.premade` is NULL for such a table. See "Custom encoder" in `docs/mysql_partman.md`. Internal: `_encode_time_by` and `_decode_value_by` (dynamic SQL), `_check_time_codec`, `_check_custom_bounds`; `_decode_bounds` decodes these tables in one ordered pass with a cursor; `_time_to_bound` refuses the method. Test `test-custom-encoder` (45 assertions).
- `partition_data_async(table, options)`, `partition_data_async_cancel(job_id)` and `partition_data_async_run()`, the equivalent of pg_partman's `partition_data_async`: the first queues a drain of the pmax partition as a row in the new table `part_async_queue` and returns at once; the disabled event `partition_data_async_event` (every minute; enable it with `ALTER EVENT`) or `partition_data_async_run` works the oldest job off with one `partition_data_proc` run per tick, keeps the job `pending` while `partition_data_in_progress` is set, and marks it `done` when pmax is empty or `failed` with the error in `message`. Options are those of `partition_data_proc` except `delete_source`, `order` and `batch_interval`; one open job per table. No view: query the table. Test `test-partition-data-async`.
- External throttle flag for asynchronous replica lag, the `max_lag` pause of gh-ost and pt-online-schema-change: a source cannot read the lag of its async replicas in SQL, so whatever watches them (a cron script, an orchestrator hook) sets a flag on the source. New table `part_throttle` (one row = on, no row = off, a row whose `expires_at` has passed = off, so a watcher that died cannot block moves for ever), procedures `throttle_set(reason, seconds)` and `throttle_clear()`, function `throttle_status()`. `partition_data_proc` and `undo_partition_proc` read the flag before every batch, whatever limit options are given, and pause like for a load limit: they sleep and re-read every second for up to `max_wait` seconds (default 60, as for the load limits), then stop before the batch with the position kept and log `paused: throttled: <reason> for <n> s, run stopped`. Because the flag needs no limit, `max_wait` alone is now accepted (it used to be refused with `option max_wait needs option max_threads_running, ...`). The flag fails closed: when `_load_check` cannot read it (table missing after a partial upgrade, privilege lost) the run pauses with `throttled: the throttle flag cannot be read`. `bin/throttle_on_replica_lag.sh` is a cron example that reads `SHOW REPLICA STATUS` (or `SHOW SLAVE STATUS`) on each replica (largest lag over all channels; a stopped or NULL channel, an unknown lag or an unreadable replica counts as lagging) and sets or clears the flag. It owns only a flag whose reason starts with the tag `throttle_on_replica_lag: ` (every reason it writes does): it never clears or overwrites one set by hand, each decision is one SQL statement, its account needs `SELECT`, `INSERT`, `UPDATE` and `DELETE` on `part_throttle`, and the credentials come from `--defaults-extra-file` instead of the crontab. Times in the table are UTC. Tests `test-throttle-script` (new), `test-throttle` (new) and `test-api-surface`.
- Test: `tests/replication/run.sh <image>` runs a source and a GTID replica (48 TAP assertions, `BINLOG_FORMAT` `ROW`, `STATEMENT` or `MIXED`) and proves that partition DDL, maintenance, retention and `partition_data_proc` replicate; CI job `replication`, opt-in locally with `MPM_REPLICATION_IMAGE`. `docs/replication.md` marks what it proves.
- `maintenance_event_definition(options)` and `run_maintenance_schema(schema)`, the equivalent of `pg_partman_bgw.dbname` and `.role`: the first returns (never runs) a `CREATE EVENT` statement with options `schema`, `name`, `every`, `definer` and `enabled`, so each application schema can have its own event, schedule and DEFINER; the event body calls `run_maintenance_schema`, which maintains the tables with `automatic_maintenance = 1` of one schema (an unknown schema is a no-op, NULL is refused). Internal: `_run_maintenance` takes a trailing `p_schema`. Tests `test-maintenance-event-definition` (SQL and shell).
- `partition_data_proc` options `max_threads_running`, `max_history_length` and `max_wait` (load-aware throttling; the source-side part of spirit's `max_lag`): before each batch the run reads `Threads_running` (`performance_schema.global_status` on MySQL, `information_schema.GLOBAL_STATUS` on MariaDB) and/or the InnoDB history list length, and while a value is over its limit it sleeps 1 second and reads again. When a pause lasts longer than `max_wait` (default 60 seconds; 0 stops at once) the run stops before moving the batch, keeps its position and logs `paused: Threads_running 12 > 5 for 60 s, run stopped`; call again to resume. Off by default, so existing calls are unchanged. Asynchronous replica lag is not visible from the source in SQL: it has its own pause, the throttle flag above. Test `test-partition-data-throttle`.
- `max_applier_queue` option (partition_data_proc and undo_partition_proc): a third limit, the largest `COUNT_TRANSACTIONS_REMOTE_IN_APPLIER_QUEUE` of `performance_schema.replication_group_member_stats`, the replica signal that Group Replication and InnoDB Cluster expose to the primary; MySQL only, and not exceeded on MariaDB or without Group Replication. It logs `paused: applier queue 900 > 500 for 60 s, run stopped`. `undo_partition_proc` now takes all four throttle options (`max_threads_running`, `max_history_length`, `max_applier_queue`, `max_wait`), checked before each batch, and a pause longer than `max_wait` stops the run like `batches` does, so a later call continues. Internal: `_load_check` and `_load_wait` take the new limit after `p_max_history`. Test `test-undo-partition-throttle`.
- `partition_data_proc` option `batch_interval` (the equivalent of pg_partman's `p_batch_interval`; with `batches` it covers `p_batch_count`): with a source table, one batch is every source row whose control value falls into one partition of the managed table, taken from the oldest interval up or, with `order` `desc`, from the newest down; intervals without rows are skipped and are no batch. A run resumes only in the mode it started in. Refused without a source table, with `method` `stage`, with `batch_size` and on epoch, text or uuid control columns. The default is false, so existing calls are unchanged. Test `test-partition-data-interval`.
- `create_partition` option `dry_run` also returns a `spirit` column with a ready-to-edit spirit command line (`_spirit_cmd`; host, user and password are placeholders); it is NULL on MariaDB, because spirit needs MySQL 8.0+. Tests `test-dry-run-commands` (SQL and shell).
- `drop_partition(table, options)`: retention once on a time or an id table with a JSON options argument, for the two pg_partman arguments the positional procedures lack. `keep_index` overrides `retention_keep_index` for this call (`p_keep_index`) and `reference_timestamp` decides which partitions are old against a given time instead of now (`p_reference_timestamp`, time tables only); `retention`, `keep_table`, `retention_schema` and `dry_run` work as in `drop_partition_time` and `drop_partition_id`, which are unchanged. Test `test-drop-partition-options`. Internal: `_retention_apply` and `_drop_partition` take the reference time and `keep_index`.
- `partition_data_proc` option `analyze` (the equivalent of pg_partman's `p_analyze`): `true` runs `ANALYZE TABLE` on the managed table once, after the run has finished (logged as action `analyze`; not after a stop by `batches`; a failed `ANALYZE` is logged and does not fail the move). The default is false, unlike pg_partman, so existing calls are unchanged. Test `test-partition-data-analyze`.
- Release bundle: a release now attaches `mysql_partman-<version>.tar.gz` (dist file, `updates/`, `bin/`, `README.md`, `CHANGELOG.md`, `docs/`), the dist file on its own and `SHA256SUMS`, built by the new `bin/make-release-bundle.sh <version> <outdir>` (reproducible: sorted list, fixed owner and time). Not signed. See `docs/release.md`.
- New index `ix_config_run (config_id, run_id, status, logged_at)` on `part_log`: the `status` view looks up the latest run and the 24 hour counts by `config_id`, and no index began with it, so each lookup read the whole log. Fresh installs have it; the update script adds it (last step, guarded).
- Scale tests: `test-scale-many-tables` (60 managed tables in one run), `test-scale-many-partitions` (one table with 1000 partitions), `test-scale-long-lists` (2259 partitions, 2253 dropped by one retention run) and `test-scale-retention-archive` (retention that exchanges partitions into archive tables, at volume).
- Scale test `test-scale-id-and-gap-fill`: `create_partition_id` over 700 partitions, id retention dropping 500 in one statement, the guard above, and `partition_gap_fill` splitting a 300-day partition.
- `examples/`: five runnable scripts (daily time series, id ranges, adopting an existing table, retention and archive, monitoring queries), run by `tests/shell/test-examples.sh`.
- tests: six `test-cov-*.sql` files (185 assertions) for the interval grammar, the option helpers, the calendar
  functions, grid and partition names, the plain helpers, `_exec` and `_log`.
- `tests/test-api-surface.sql` pins the public routines, their parameters, the views and the columns of the
  configuration tables; `docs/api_stability.md` states what is public and how it may change.
- tests: `test-gap-fill-text-uuid.sql` (69 assertions) runs `partition_gap_fill` on a `text_format` table and on UUIDv7 tables (`BINARY(16)` and `CHAR(36)`): dry run, daily pieces, bounds in the column's format, rows per piece, second run.
- tests: `test-partition-data-names.sql` (stage drain with the same table name in two schemas, dotted and 64-character names), `test-handler-paths.sql`.
- tests: `test-subpart-key-text-uuid.sql` (24 assertions) runs KEY subpartitions on the text and UUID layouts: KEY on a `CHAR(19)` compact text column, KEY on two columns with a UUIDv7 `BINARY(16)` column, KEY on a case-insensitive `CHAR(36)` UUIDv7 column; creation, method in `information_schema`, subpartition count per partition, premake, retention.
- `part_async_queue.resumes`: how many times a worker took a job over from a worker that stopped during the run. A `running` job found with `resumes` at 3 is set `failed` instead of run again, so a job that brings the server down does not loop forever. Tests: `test-async-resume-cap.sql` (11 assertions).
- tests: `test-review-r6.sql` (14 assertions) covers the fixes of review round 6: async job order by `runs`, a failed job not run again, the in-progress flags of `partition_data_proc` and `undo_partition_proc`, a NULL from `time_decoder`, bound case on adoption with a text encoder; `shell/test-schema-lock-wait.sh` (12 assertions) checks that `run_maintenance_schema` waits for `partman.maintenance` while `run_maintenance` skips.
- tests: `test-migrate-zabbix.sql` (15 assertions) follows the Zabbix steps of `docs/migrate_to_partman.md`: a `RANGE (clock)` table on a signed `INT` with Zabbix partition names and no pmax is refused twice (epoch fit, then the method), rebuilt to `INT UNSIGNED` and `RANGE COLUMNS(clock)`, adopted with the guide's call; old names kept, premake by `ADD PARTITION`, an insert past the last bound refused, retention without archive tables.

### Changed

- Internal: `_bounds` takes a second argument, `p_stats`. With 0 it does not read or recompute the InnoDB statistics (`table_rows`, `data_bytes`, `index_bytes` stay NULL); `show_partitions` and `show_partition_info` pass 1, partition creation, gap fill, `show_partition_name` and each `partition_data_proc` batch pass 0. Test `test-decode-bounds`.
- Internal: for a time table `_maintain_core` reads `information_schema.PARTITIONS` once per run (through `_decode_bounds`, which also fills the layout) instead of twice; a failing bound decode is raised after the layout check, as before.
- Internal: the archive loop of `_retention_apply` (`retention_keep_table = 1`) looks up the existing archive tables of the whole backlog in one query and builds the column signature of the source table once, instead of per partition.
- Maintenance reads less of `information_schema.PARTITIONS`. `_maintain_core` reads the layout of a table once (into a session table) instead of five times, `_retention_apply` takes the partition count of a time table from `_decode_bounds`, and `_decode_bounds` has a new internal parameter `p_stats`: maintenance and retention pass 0 and no longer make MySQL 8 compute the `TABLE_ROWS`, `DATA_LENGTH` and `INDEX_LENGTH` statistics of every partition; `_bounds` passes 1. No behaviour change. Test: `test-decode-bounds` (18 assertions). The routines come with the install file; the update script needs no change.
- fix: `partition_data_proc` and `undo_partition_proc` read `partition_data_in_progress` and `undo_in_progress` again after taking `partman_data_<id>`, so a run started between the check and the lock is refused; the async worker releases its lock only after a failed job is recorded, and picks the pending job with the fewest `runs` first; `run_maintenance_schema` waits up to 60 s for `partman.maintenance` instead of skipping at once; custom encoder guards: a NULL bound or an invalid decoded datetime fails, the round trip check treats NULL as a failure, bounds are compared byte by byte, quoted text must fit 40 characters; the adopted `dry_run` result has the `spirit` column like the new-layout one; `throttle_clear` deletes by key (works under `sql_safe_updates`); `status` comment says NULL for custom encoders; `maintenance_event_definition` notes that its text needs a session without `NO_BACKSLASH_ESCAPES`.
- docs: `docs/best_practices.md` no longer says a large `DROP PARTITION` is cheap on replicas; it points very large partitions to exchange first and to `docs/design_large_drop.md`.
- docs: new `docs/design_large_drop.md`, a design note on dropping very large partitions: where the time goes in `DROP PARTITION` (MDL, unlink of the `.ibd`, buffer pool, adaptive hash index, replicas), the options in use (hard link before the drop, exchange first, DELETE batches, `TRUNCATE PARTITION`), the supported path (`retention_keep_table = 1`, drop the archive off peak) and a proposed `bin/slow_drop_table.sh`. Nothing is implemented; claims not yet tested on a server are listed apart. `docs/scope.md` has a row for it.
- The comments of `part_log.action` (all eleven actions the code writes, it named five), `part_config.partition_method` (lists `range_columns_custom`) and `part_config.partition_interval` (lists the unit `second`) are updated. Metadata only; the update script applies them to existing installs with `ALTER TABLE ... MODIFY COLUMN`, so upgraded and fresh schemas stay identical.
- The check that an update script refuses to run twice no longer accepts a comment: the new `bin/check-update-guard.sh` (used by `tests/lint.sh` and `bin/release-check.sh`) strips the SQL comments and requires the real `SIGNAL ... 'partman: update P--V already applied'` and the `CALL _guard();` that runs it; a script that is only `DO 0;` is exempt. `updates/mysql_partman--0.8.0--0.9.0.sql` had no guard and now has one (it looks at the new index), so a second run is refused, as the older update scripts that change tables do.
- `partition_data_async` now refuses at enqueue the option combinations that `partition_data_proc` would refuse when the job runs: `stage_table` or `allow_triggers` without `method` stage, a `stage_table` that is not a table name of 1 to 64 characters, `method` stage on a table with `time_encoder` and `time_decoder`, and a table without pmax (`has_pmax = 0`), with the same error messages. Checks that depend on the state of the database when the job runs (existing staging table, triggers) stay in `partition_data_proc`. `test-partition-data-async` has 5 more assertions (59).
- `bin/throttle_on_replica_lag.sh` marks its flag with the tag `throttle_on_replica_lag: ` at the start of every reason it writes, and owns only a flag whose reason starts with that tag (it used to be `replica `, which a manual reason such as `replica maintenance window` could match and lose to the script). Test `test-throttle-script` keeps its 20 assertions.
- `test-upgrade` also checks that after `0.8.0--0.9.0` (and after the install file over it) `part_async_queue` and `part_throttle` are empty and the setting `test_hooks` is `off`, as in a fresh install (154 assertions).
- Test hooks are gated: the session variables `@partman_test_threads_running`, `@partman_test_history_length` and `@partman_test_applier_queue` changed the load that `_load_check` read for any session with `EXECUTE`, so one could fake a low load and get past a throttle limit. They are now honoured only while the new setting `test_hooks` is `on` (default `off`; read by the new `_test_hooks_on()`; only an account that can write `part_settings` can turn it on). The test suite turns it on in `tests/tap/reset.sql`. `test-throttle` has 4 more assertions.
- The test suite is portable to MariaDB: MySQL-only session settings go through TAP helpers, assertions that cannot apply there are reported as passing `# SKIP mariadb` results with the same plan count, the three upgrade tests skip their whole plan, and `MYSQLDUMP` names the dump tool. Measured on `mariadb:11.8` and `mysql:8.4` on 2026-11-12: every file passes (the lock-timing tests can fail under full-run load and pass alone); MySQL assertions are unchanged.
- `dump_partitioned_table_definition` writes the option keys in the order MySQL stores them, so MariaDB prints the same text; the MySQL output is unchanged. `bin/dump_partition.sh` drops `--set-gtid-purged=OFF` when the dump tool is MariaDB's.
- on an `id` table, a maintenance run that refuses premake because `MAX(control)` is more than `max_partitions_per_run` partitions ahead now also skips retention and logs a `retention` alert. Retention is measured from that same value, so one bad high id used to drop every partition older than it minus `retention`.
- with `retention_keep_table = 1`, a failed `CREATE TABLE` or `EXCHANGE` for one expired partition no longer stops the loop: the error is logged, the run still reports failure (`maintenance_last_run` stays NULL) and the later expired partitions are archived; a partition is dropped only after its own exchange. With `retention_keep_index = 0`, an archive filled by an interrupted `EXCHANGE` (rows in it, partition empty, same columns as the table) now also loses its secondary indexes. `test-retention-archive-failure` has 59 assertions.
- docs: `docs/mariadb.md` and the comment in `_create_partition` now say that MariaDB `INTERVAL` / `AUTO` partitioning exists only for `SYSTEM_TIME` in 11.8 (checked on `mariadb:11.8`), which `create_parent` already refuses. No code change.
- tests: `test-time-retention-schema` no longer skips the unknown-schema error assertion on MariaDB; it checks `errno` and `Unknown database` in the log message there, and `errno 1049:` on MySQL (14 assertions, as before). New `shell/test-guard-version-sync.sh` (5 assertions, no database) keeps the version check of `sql/guards.sql` and of the 0.8.0 to 0.9.0 update script identical.
- docs: the reference, usage, how-to and FAQ were checked against the code; missing options, `version()`, `range_columns_text` and wrong signatures corrected.
- Internal: bound decoding for `_bounds`, retention and maintenance goes through one procedure, `_decode_bounds`, which fills the session table `_partition_decoded` (position, name, bound as stored, upper bound as an instant); `_bounds`, `_retention_apply` and `_maintain_core` read that table instead of calling `_bound_to_time` inside queries on `information_schema` (the first two steps of the time encoder design). No behaviour change. Test `test-decode-bounds`.
- Internal: procedures convert between instants and bound text or row values through `_encode_time(id, t, OUT txt)` and `_decode_value(id, val, OUT t)`, which read the method, epoch and control type from `part_config` and wrap `_time_to_bound` and `_value_to_time` (step 3 of the time encoder design); `_create_until`, `_maintain_core`, `partition_gap_fill`, `show_partition_name`, `partition_data_proc` and the uuid check of `create_partition` use them. Sites inside queries over rows, and those that run before the configuration row exists, still call the functions. No behaviour change. Test `test-encode-decode`.
- CI: MariaDB 10.11 and 11.4 are in the required matrix; the whole suite passes on both.
- docs: `docs/mariadb.md` is now the MariaDB support document (known differences, what the suite skips).
- The custom encoder check samples each month 2000-2038 and consecutive days, hours, minutes and seconds around a leap day and a year end (about 450 + 270 instants) besides the 5 fixed ones, so an encoder that breaks order inside a month, day or hour is refused at create time; `test-custom-encoder` has 1 more assertion (39).

### Fixed

- The `lock_wait_timeout` of `part_config` is clamped to 1..3600 also in partition creation (`_create_until`), `run_analyze`, `partition_data_proc` and `undo_partition_proc`, as `docs/concurrency.md` says; a typo no longer gives an unbounded metadata lock wait. Test `test-run-analyze` (20).
- `drop_partition_time` and `drop_partition_id` refuse a `p_keep_table` other than 0, 1 or NULL (`partman: p_keep_table must be 0, 1 or NULL`) before any change; a value such as 2 no longer skips the subpartition and retention schema checks. Test `test-drop-partition-options` (52).
- `check_default` skips only a missing table (1146), schema (1049) or `pmax` partition (1735); other errors (lock timeout, deadlock, privileges) are raised instead of reporting the table as clean. Test `test-check-default` (16).
- `dump_partitioned_table_definition` carries `premake` in `update_config`, so a table with premake 0 restores with premake 0 (the `create_partition` options still say at least 1). Test `test-dump-definition` (27).
- `run_maintenance_table` and `run_maintenance_proc` refuse `p_analyze` other than 0, 1 or NULL (`partman: analyze must be 0, 1 or NULL`) instead of counting any non-zero as true; an `analyze_new_partition` outside 0 and 1 follows the setting. Test `test-analyze` (18).

- `_server_version()` removes a leading `5.5.5-` (the MariaDB replication prefix) from `VERSION()` before it parses it, as `sql/guards.sql` does; `5.5.5-10.11.6-MariaDB` gives 101106, not 50505. Test: `test-server-flavor.sql` (7 assertions).
- The MariaDB test containers start with the `wait/lock/metadata/sql/mdl` instrument on, so the long-transaction pre-check is tested there (`shell/test-least-privilege.sh`, `shell/test-long-trx.sh`); they skip only when `performance_schema` or the instrument is off.
- The result set of a dry run (`run_maintenance_table(..., 1)` and the other dry runs) lists the `error` and `alert` rows of the run next to the `dry_run` rows, so a broken table no longer looks clean. Test: `test-dry-run-commands.sql` (24 assertions).
- `_create_until` (`create_partition_time`, `create_partition_id`) and `partition_gap_fill` raise a clear error when the time encoder gives a NULL bound or `_time_add` passes the DATETIME range (`partition boundary is past the supported DATETIME range`), as `_maintain_core` does; before, the partition was left out silently or PREPARE failed with an obscure message. Test: `test-create-partition-time.sql` (30 assertions).
- `undo_partition` and `config_cleanup` take `GET_LOCK('partman.maintenance')` like `drop_partition` and `partition_gap_fill`, so they never overlap a maintenance run; they wait up to the table's `lock_wait_timeout`, then raise an error. Test: `shell/test-manual-lock.sh` (27 assertions).
- `undo_partition` also takes `GET_LOCK('partman_data_<id>', 0)`, the lock of `partition_data_proc` and `undo_partition_proc`, and reads the in-progress flags under it. While one of those procedures runs (even before it has set its flag), `undo_partition` raises 'another partition_data_proc or undo_partition_proc is running for this table' and changes nothing. Both locks are released on success and on error. Test: `shell/test-manual-lock.sh` (3 new assertions).
- `_move_columns` left out columns with `DEFAULT CURRENT_TIMESTAMP` or `DEFAULT (expr)` (EXTRA `DEFAULT_GENERATED` on MySQL 8) as if they were generated, so `partition_data_proc`, `undo_partition_proc` and the `stage` method stored the column default instead of the row's value. Only `VIRTUAL GENERATED` and `STORED GENERATED` columns are skipped now. Test: `test-generated-column.sql` (43 assertions).
- `_parse_interval` refuses a number of more than 15 digits in a time interval or 18 digits in an id interval with the usual `invalid ... interval` error, instead of raw error 1264. Test: `test-cov-interval-variants.sql` (2 more assertions).
- uuid7 and uuid1 control columns work on MariaDB: MariaDB shows a `BINARY(16)` bound whose bytes are valid utf8 as a quoted string instead of hex, and the new internal function `_bin_bound_hex` decodes both forms, so `create_partition` no longer refuses them there. Tests: `test-cov-bin-bound-hex.sql` (12 assertions); `test-uuid-variants.sql` and `test-gap-fill-text-uuid.sql` no longer skip on MariaDB.
- `_decode_bounds` drops its temporary table `_partition_decoded_t` when the user function of a custom time encoder raises an error, instead of leaving it in the session.
- MariaDB 10.11 and 11.4 install port: `_run_maintenance` reads `@@GLOBAL.server_uuid` with dynamic SQL on MySQL only, so the install file no longer stops with error 1193; `_create_partition` refuses `PARTITION BY SYSTEM_TIME` tables. MySQL behaviour is unchanged. CI measured the suite on MariaDB 11.4 (2936 passed, 239 failed) and 10.11 (2931 passed, 244 failed); MySQL 8.0.39, 8.4 and latest stay at 3158 passed, 0 failed. See `docs/mariadb.md`.
- on a `TIMESTAMP` table in a zone with daylight saving, an interval shorter than a day failed with `VALUES LESS THAN value must be strictly increasing` when a step fell in the hour skipped in spring. That step is now left out of `create_partition`, maintenance and `create_partition_time`; the partition before it ends at the end of the gap. `partition_gap_fill` leaves it out too.
- `show_partition_name` on a `TIMESTAMP` table in a zone with daylight saving compared local wall-clock times, so a local time that does not exist (the hour skipped in spring) named the partition before the gap while the server stores the row in the one after it. It now compares the epoch value the server stores (also for the repeated hour of autumn); DATETIME, DATE and every other value behave as before.
- `run_analyze`, `undo_partition`, `create_partition_time`/`create_partition_id` and `check_unique` restore the caller's `lock_wait_timeout` / `group_concat_max_len` when a statement fails.
- a configuration row that disappears during a maintenance run is logged as an error for that table instead of ending the whole run.
- retention (`run_maintenance`, `drop_partition_time`/`drop_partition_id`) and `partition_gap_fill` held their partition lists in 64 KB variables, so one run that dropped more than about 1900 partitions, or one gap of more than about 850, failed with a data too long error. The lists and the dry-run `statement` column are now `LONGTEXT`.
- option keys of `partition_data_proc` and `undo_partition_proc` are matched case sensitively (`{"Batch_Size": 5}`
  was accepted and then ignored) and a key containing a comma is refused.
- `create_partition` refused to adopt a table already partitioned on a UUIDv7 `CHAR(36)` column ("existing bounds do not look like UUID text"); the bound check expected one character too many.

## 0.8.0 (2026-11-10)

No table change: `updates/mysql_partman--0.7.0--0.8.0.sql` is a placeholder, and `dist/mysql_partman--0.8.0.sql`
installs straight over 0.7.0. The routine count stays 69.

- `partition_data_proc` option `method` for the pmax drain (no source table): `'reorganize'` (the default, the
  REORGANIZE slices of 0.6.0, unchanged) or `'stage'`. The stage method moves the rows of `pmax` in batches with row
  locks only, as pg_partman does for its default table: phase `out` moves them, `batch_size` rows per transaction,
  into a staging table (`CREATE TABLE ... LIKE`, no partitioning), and phase `in` copies them back after creating
  the partitions each batch needs, so `pmax` is nearly empty when it is split. It needs a primary key of the managed
  table (the restrictions of a source table), refuses a table with triggers unless `allow_triggers` is true, and
  drops the staging table when it finishes. Staged rows are not visible in the table between the two phases.
- Options `stage_table` (name of the staging table, default `<table>_pmax_stage`) and `allow_triggers` (false);
  both need `"method": "stage"`. `method` is refused with a source table.
- The stored position of a pmax drain gets `method`, `phase`, `stage`, `key`, `rows` and `rows_in` for `stage`;
  a position without `method` is a `reorganize` run. A rerun must use the same method, and `batches` counts the
  batches of both phases. A batch that fails (a duplicate key inserted meanwhile, for example) is rolled back, the
  staged rows stay in the staging table, and the next call resumes.
- Docs: "Rows in pmax" runbook in `docs/usage.md`; the parity and scope matrices name the stage method.
- Tests: `test-partition-data-stage`; `tests/shell/test-upgrade.sh` and `test-upgrade-functional.sh` cover
  0.7.0 to 0.8.0, with the fixture of 0.7.0.
- Tests: `shell/test-stage-concurrent.sh` (8) drains `pmax` with the stage method while a second session keeps inserting: no row lost or duplicated, staging table dropped, no error logged.

## 0.7.0 (2026-11-10)

Table change: apply `updates/mysql_partman--0.6.0--0.7.0.sql` to a 0.6.0 install, then install
`dist/mysql_partman--0.7.0.sql`. The install file refuses to run on the 0.6.0 layout, and the update refuses
to run twice. The new routines `_part_place`, `_innodb_name`, `_text_format`, `_server_flavor`, `_server_version`, `_split_name`, `_shell_quote`, `_gh_ost_cmd` and `_pt_osc_cmd` make 69 routines. The update also sets the `part_log.status` column comment (comment only), so an upgraded 0.6.0 equals a fresh install.

- Option `datetime_string` for `create_partition`: a `DATE_FORMAT` pattern for the date part of time partition
  names (tokens `%Y %m %d %H %i %s` and `_`), stored in `part_config.datetime_string`; the 0.6.0 to 0.7.0 update
  adds the column.
- Option `text_format` (`datetime`, `date`, `compact`, `iso8601`, `yyyymmdd`) for `CHAR`/`VARCHAR` time control
  columns: `RANGE COLUMNS` on fixed-width text, method `range_columns_text`, key kept in `part_config.epoch` as
  `text_<format>`.
- `bin/upgrade.sh`: one-command upgrade (detects the installed version, applies the update scripts in order,
  reinstalls from dist; `--dry-run`), and `docs/upgrading.md`.
- `_server_flavor()` and `_server_version()`. `_bounds` and `_run_maintenance` read the MySQL-only system variables
  (`information_schema_stats_expiry`, `super_read_only`, `innodb_read_only`) through dynamic SQL, so the install
  file loads on MariaDB.
- CI: `static` job (dist drift, `tests/lint.sh` SQL rules, shellcheck at warning level) gating the test job;
  non-blocking MariaDB job.
- Docs: `docs/cookbook.md`, 11 operational recipes.
- UUID: option `uuid` accepts `"v1"` (`BINARY(16)` from `UUID_TO_BIN(UUID(), 1)`, `partition_method`
  `range_columns_uuid1`) and `"v7"` on `CHAR`/`VARCHAR(36+)` (`range_columns_uuid7_text`); both partition by time in
  UTC.
- Docs: migrating from hand-rolled partitioning (`docs/migrate_to_partman.md`).
- `bin/release-check.sh`, `docs/release.md` and a tag-only `release.yml` workflow: release checklist and consistency
  check without a database.
- The `dry_run` gh-ost and pt-online-schema-change command lines are single-quoted for a POSIX shell
  (`_shell_quote`); no `pt_osc` line, and a note, when a name has a comma (`test-dry-run-commands`).
- `create_partition` option `dry_run`: validates, changes nothing, returns `alter_sql`, `partition_clause`, `gh_ost`,
  `pt_osc` and `note`; a table with rows needs no `allow_copy`.
- Fixed: dropped `CAST(... AS JSON)` from `dump_partitioned_table_definition` and `_batch_range` (now
  `JSON_EXTRACT`/`JSON_MERGE_PATCH` on literals), so both routines can be created on MariaDB; MySQL output is
  unchanged.
- Docs: `docs/pg_partman_comparison.md` (pg_partman to mysql_partman map) and `docs/parity.md` (item-by-item parity
  table).
- Tests: functional upgrade test (tables created on each release fixture, 0.2.0 to 0.6.0, keep working after the
  update chain and the current install); odd identifiers end to end (quote, backslash, `LIKE` wildcards, reserved
  words, 64 characters, accents, space, dots and backticks); HASH subpartitions on the text and UUID layouts (`test-subpart-text-uuid`).
- Fixed: schema and table names may contain dots and backticks when quoted; one parser `_split_name` replaces the
  ad hoc splitting (schema `a.b` with table `c` no longer collides with schema `a` and table `b.c`);
  qualified-name parameters are `VARCHAR(261)`.
- Tests: `run.sh` can start MariaDB images (`MPM_IMAGES=mariadb:11.4`); `MPM_CLIENT` selects the client binary.
  MariaDB is not supported yet: the expected failures are listed in `docs/mariadb.md`.
- Docs: `docs/quickstart.md`, `docs/concurrency.md` (locks, MDL, online schema change tools, backups).
- Subpartitions: `create_partition` options `sub_partition_method` (`hash` or `key`), `sub_partition_expr` and
  `sub_partitions`. Premake, retention by `DROP`, gap fill, manual create and drop, `partition_data_proc`,
  `undo_partition`, `undo_partition_proc` and the definition dump work on them. Adoption of an already
  subpartitioned table reads the method and count from the table; `LINEAR` variants are refused.
- The 8192 limit counts subpartitions everywhere; `status.partitions_left` too. `partitions` and `status` show one
  row per partition with rows and sizes summed over its subpartitions.
- `retention_keep_table = 1` is refused on subpartitioned tables (`EXCHANGE` fails there): at registration, in
  `drop_partition_time` and `drop_partition_id`, and as a logged retention error in maintenance.
- `partition_data_directory` option: `DATA DIRECTORY` on new partitions (the directory must be listed in the server's
  `innodb_directories`). There is no per-partition `TABLESPACE` option: MySQL refuses shared tablespaces for
  partitioned tables (`A partitioned table is not allowed in a shared tablespace`), so `partition_tablespace` is an unknown option.
- `part_config` gets `sub_partition_method`, `sub_partition_expr`, `sub_partitions`, `partition_data_directory`.
- New tests `test-subpart-hash`, `test-subpart-key`, `test-subpart-adopt`, `test-subpart-id`, `test-data-directory`;
  `tests/shell/test-upgrade.sh` covers 0.6.0 to 0.7.0.
- Adopting a KEY subpartitioned table with no expression text no longer makes the dumped `partition_by` NULL.
- `_bounds` restores `information_schema_stats_expiry` when it fails.
- Wording fixes: install header (the event is created only if missing), EXCHANGE validation in
  `docs/architecture.md`, view security in `docs/monitoring.md`.
- A partition boundary past the `DATETIME` range (year 9999) now raises `partman: partition boundary is past the
  supported DATETIME range` in `create_partition`/`create_parent`, `create_partition_time` (nothing is created) and
  maintenance (logged as an error for that table), instead of `VALUES LESS THAN (NULL)` or a premake loop that ended
  silently.
- The instant-column check before `EXCHANGE` (`retention_keep_table = 1`) matches `INNODB_TABLES.NAME` in InnoDB's
  filename encoding through the new `_innodb_name`: tables and schemas with a space, dash or other special
  character are now checked. Names with accented letters or characters outside the BMP are not checked (as without
  `PROCESS`). New test `test-innodb-name`.
- Test fixes: expected counts in `test-subpart-id`, `test-subpart-key`, `test-subpart-adopt`; `tap.has_partition` counts a
  subpartitioned partition once; reset also drops `partman.tap_boom`. CI: timeout, concurrency, read-only permissions.
- Second intervals: `'<n> second'` (plural accepted) on `DATETIME` and `TIMESTAMP` columns, like pg_partman's
  down-to-one-second intervals. Boundaries align to multiples of the interval since midnight (`30 second` gives
  :00 and :30) and the interval must divide 86400 seconds (`7 second` is refused). Partitions are named
  `pYYYYMMDD_HHMISS` with the real seconds, for example `p20261110_130045`. `_parse_interval`, `_time_floor`,
  `_time_add`, `_time_steps` and `_time_name` handle the unit; premake, retention, `show_partition_name`, gap fill,
  adoption of a `RANGE COLUMNS` layout and the dump work on it. The `max_partitions_per_run` guard and the 8192
  limit are unchanged, so a 1 second table that was not maintained for an hour logs the premake alert instead of
  creating 3600 partitions. A second interval on an adopted `TO_DAYS` layout is refused like minute and hour.
  A `DATE` column is refused. New test `test-interval-second` (43); `test-time-10min` now expects `7 second` to
  be refused for not dividing a day (it expected `30 second` to be invalid).
- `partition_data_proc` option `order` (`'ASC'` default, `'DESC'`, case-insensitive, JSON null = default), like
  pg_partman's `p_order`: with a source table, `DESC` pages by decreasing primary key (`WHERE key < last key
  ORDER BY key DESC`), so the highest keys move first. The position stores the order, a resume with another order is
  refused, and a position written before the option counts as `ASC`. `DESC` without a source table (the pmax drain,
  which can only create partitions upwards) and any other value are refused with `partman: ` errors. The internal
  `_batch_range` takes the order as a new argument (no new routine, so still 62). New test
  `test-partition-data-order` (43).
- `_time_add` returns NULL on overflow in strict mode too (error 1441 is handled), so every guard reports `partman: partition
  boundary is past the supported DATETIME range`; `show_partition_name` refuses such a value.
- Fix: retention no longer splits partition names on commas. A partition named with a comma (`p1,p2`, legal when
  backtick-quoted, possible on an adopted table) made `DROP PARTITION` name `p1` and `p2` instead, which could drop
  the wrong partitions (real neighbours with those names), and the archive loop archived the wrong pieces.
  `_retention_apply` now builds the quoted list straight from `information_schema` and hands names to the archive
  loop hex-encoded, and raises `group_concat_max_len` so a list is never cut. New test `test-partition-name-comma`.
- New test `shell/test-view-privileges.sh`: an account with `SELECT` on `partitions` and `status` only. Documented
  property: it sees the schema and name of every managed table (from `part_config`) but no partition, and cannot call
  any routine; grant the views to operators only (`docs/architecture.md`, `docs/monitoring.md`).

## 0.6.0 (2026-11-10)

Table change: apply `updates/mysql_partman--0.5.0--0.6.0.sql` to a 0.5.0 install, then install
`dist/mysql_partman--0.6.0.sql`. The install file refuses to run on the 0.5.0 layout, and the update refuses
to run twice.

- `bin/create_definer.sql`: a least-privilege owner account, with each grant explained and a variant with
  grants per schema. `bin/dump_partition.sh`: `mysqldump` of an archive table with SHA-256 and metadata files,
  a verify step, and a drop only with `--drop` after verification.
- `tests/run.sh` reads `MPM_TAG` (container `mpm-<image>-<tag>`) so two runs can share a host.
- New pages: `docs/managed_services.md` (RDS, Aurora, Cloud SQL, Azure), `docs/replication.md`, `docs/faq.md`.
- `part_config` gets `partition_data_in_progress`, `partition_data_position` and `undo_in_progress`.
  Scheduled maintenance logs `skipped` for a table whose copy or undo is unfinished.
- `partition_data_proc(table, source_table, options)`: copies or moves rows from a plain table into the managed
  one in keyset-paged batches on the primary key (composite keys included), one transaction per batch, creating
  the partitions each batch needs first. Resumable from the stored position. With a NULL source it drains `pmax`
  into new partitions in slices. Options `batch_size`, `batches`, `sleep`, `delete_source`, `lock_wait_timeout`.
  An advisory lock (`GET_LOCK`) refuses a second concurrent run for the same table.
- `undo_partition(table, keep_config)`: blocking `REMOVE PARTITIONING`.
- `undo_partition_proc(table, target_table, options)`: moves the rows out partition by partition in batches,
  drops each emptied partition, then removes the partitioning and the config row. Option `keep_partitions`.
  Resumable; refuses when rows arrive in an emptied partition.
- `create_partition` option `allow_copy`: partitions a table that has rows with one `ALTER TABLE ... PARTITION BY`,
  from the oldest row (or `start_partition`) to `premake` intervals past the newest. More than 8191 partitions
  is refused before any change.
- Internal helpers `_option_keys`, `_option_int`, `_pk_columns`, `_key_literals`, `_move_columns`,
  `_batch_range`, `_batch_copy`.
- `max_lag` is not implemented (an unknown option is refused); use `sleep`. Binary, float, enum and set primary
  key columns cannot be paged and are refused, so a table whose only key is a `BINARY(16)` UUIDv7 can use
  `undo_partition` but not the batched procedures.
- Docs: new `docs/migrate_to_partman.md` (in place, new table plus swap, adopt; coming from
  yahoo/mysql_partition_manager and Zabbix scripts; going back), README, reference and howto updated.
- Fixed: statements longer than 64 KB (a big `allow_copy` or `REORGANIZE`) were truncated or failed in `_exec`,
  `_log` and the maintenance core; the columns are now `LONGTEXT`. The new exit handlers did not release a lock
  that was never taken (`RELEASE_LOCK(NULL)` raised error 3057 and hid the real message); fixed and covered by
  the refusal tests.
- Tests: `test-create-partition-allow-copy` (37), `test-long-statement` (8), `test-partition-data-source-time`
  (40), `test-partition-data-source-id` (25), `test-partition-data-resume` (38), `test-partition-data-pmax` (34),
  `test-undo-partition-time` (52), `test-undo-partition-id` (23), `shell/test-concurrent-data.sh` (9);
  `shell/test-upgrade.sh` now 95 assertions with the 0.5.0 to 0.6.0 steps and a 0.5.0 fixture.
  `test-create-partition-options` no longer expects `allow_copy` to be rejected.
- Review fixes: `create_parent` and `create_partition` refuse a nullable control column (`partman: <column> is nullable; the control column must be NOT NULL`); NULL rows would sit in the lowest partition and retention would remove them.
- Review fixes: `drop_partition_time`, `drop_partition_id` and `partition_gap_fill` (not dry runs) hold `GET_LOCK('partman.maintenance')` like scheduled maintenance, wait up to the table's `lock_wait_timeout`, then raise an error.
- Review fixes: `lock_wait_timeout` and `group_concat_max_len` are restored when maintenance, adoption, a manual drop or gap fill fails; `run_maintenance` releases its lock and clears the run id on any error.
- Review fixes: `status.last_status` ranks `skipped` (between `skip` and `retry`); `part_log.status` comment and reference list it (comment changed by `updates/mysql_partman--0.5.0--0.6.0.sql`).
- Review fixes: retention quotes a backtick in a partition name when dropping; `build.sh --definer` refuses characters that break sed or the SQL.
- Maintenance also skips (one `skipped` row) when `@@innodb_read_only = 1` (Aurora readers) or when this server is a Group Replication member that is not PRIMARY (`_skip_reason`; the live Group Replication read is untested). Tests `test-skip-reason`, `test-session-restore`, `test-retention-odd-names`, `shell/test-manual-lock.sh`, `shell/test-build-definer.sh`.

## 0.5.0 (2026-11-10)

Table change: apply `updates/mysql_partman--0.4.0--0.5.0.sql` to a 0.4.0 install, then install
`dist/mysql_partman--0.5.0.sql`. The install file refuses to run on the 0.4.0 layout, and the update refuses
to run twice.

- `part_config` gets `partition_method` (`range_columns`, `range_unix_timestamp`, `range_int_epoch`,
  `range_to_days`, `range_to_seconds`, `range_year`, `range_columns_uuid7`, `list_columns`), `epoch` (`none`,
  `seconds`, `milliseconds`, `microseconds`, `nanoseconds`), `has_pmax` and `time_zone`. Existing tables are
  `range_columns` with a pmax and behave exactly as before.
- Partition bounds are read and written through one conversion pair (`_bound_to_time`, `_time_to_bound`),
  used by the planner, retention, pmax repair, `show_*`, the manual procedures, gap fill and the
  `partitions` and `status` views.
- `TIMESTAMP` columns: `PARTITION BY RANGE (UNIX_TIMESTAMP(col))` (`FLOOR(...)` around it for `TIMESTAMP(n)`)
  with integer bounds. The session time zone of `create_partition` is stored in `part_config.time_zone`;
  maintenance and the manual and `show_*` procedures set the session zone to it and restore it afterwards,
  also on error. Names and daily bounds are local dates of that zone. Named zones need the time zone tables.
- Option `epoch` (`seconds`, `milliseconds`, `microseconds`, `nanoseconds`) on an integer column: time
  partitioning with `RANGE COLUMNS(col)` and integer bounds computed in UTC. A unit whose values up to the year
  2100 do not fit the column type, and `epoch` on a non-integer column, are refused.
- Adoption of tables that are already partitioned by `RANGE (TO_DAYS(col))`, `RANGE (TO_SECONDS(col))`,
  `RANGE (YEAR(col))`, `RANGE (UNIX_TIMESTAMP(col))` (also `FLOOR(...)`), integer-epoch `RANGE COLUMNS`, or
  `LIST COLUMNS` with one id per partition. The method is stored in `partition_method`; maintenance, retention,
  pmax repair, gap fill, the manual procedures and `dump_partitioned_table_definition` use the same function.
  A layout that does not fit (another expression, an interval finer than the layout, a last partition that
  is not `pmax`) is refused with a message and nothing is registered.
- Option `pmax` false: a layout without the MAXVALUE partition, created or adopted, grown with
  `ALTER TABLE ... ADD PARTITION` (`has_pmax` 0). Retention and `drop_partition_*` never remove the last
  partition; `check_default` skips these tables; a MAXVALUE partition found on such a table is logged as an
  error and left alone.
- Option `list` on an id column with interval `'1'`: `LIST COLUMNS(id)`, one `VALUES IN (n)` partition per id,
  no catch-all, premake from the highest id, `show_partitions` bounds n and n + 1.
- Option `uuid` `"v7"` (experimental) on a `BINARY(16)` column: time partitioning by the 48-bit millisecond
  prefix of UUIDv7, bounds are the smallest UUID of the boundary instant in UTC. The bounds are read back
  after creating or adopting; a server that renders them differently gets
  `partman: uuid7 control columns are not supported on this server version` and nothing is registered.
- `show_partitions`, `show_partition_info`, `show_partition_name` and the `partitions` view show date-time
  bounds for `TIMESTAMP`, epoch, `TO_DAYS`, `TO_SECONDS`, `YEAR` and UUIDv7 tables, and the id and value + 1 for
  `LIST` tables.
- Fix: retention by id on a `LIST` layout compared the value of a partition with the cut instead of value + 1,
  and dropped the partition that holds the cut.
- Error messages of `create_partition` and the planner that were longer than the 128 characters `SIGNAL`
  allows (and lost their hint) are shortened.
- Tests: `test-timestamp.sql`, `test-time-epoch-*.sql`, `test-adopt-to-days.sql`, `test-adopt-to-seconds.sql`,
  `test-adopt-year.sql`, `test-adopt-unix-timestamp.sql`, `test-adopt-epoch.sql`, `test-no-pmax.sql`,
  `test-id-list.sql`, `test-uuid7.sql`, new rejections in `test-create-partition-options.sql`, the 0.4.0 to
  0.5.0 upgrade in `tests/shell/test-upgrade.sh`. `test-create-parent-rejections.sql` and
  `test-create-partition-options.sql` no longer expect `TIMESTAMP` to be refused (they use a `DOUBLE` column), and the
  old `epoch is not available` and `pmax is not available` rejections became the new option rejections.
  `test-run-maintenance-proc.sql` no longer asserts upper time limits tight enough to fail on a loaded server.
- Documentation corrected: `part_config.id` is `INT UNSIGNED`, `control_type` holds the `DATA_TYPE`, the guide
  no longer says the zone of the maintenance session decides the `TIMESTAMP` bounds.

## 0.4.0 (2026-11-10)

No table changes: install `dist/mysql_partman--0.4.0.sql` over 0.3.0.
`updates/mysql_partman--0.3.0--0.4.0.sql` is an empty placeholder.

- Inspection: `show_partitions(table, order)`, `show_partition_info(table, partition)`,
  `show_partition_name(table, value)`, `check_default(exact_count)`, `check_unique(table)`
  (informative: every PRIMARY/UNIQUE key and what partitioning means for it; nothing is scanned),
  `run_analyze(table)` (NULL = all managed tables, logged).
- Views `partman.partitions` and `partman.status` (monitoring and exporters).
- Manual operations: `create_partition_time(table, until)` and `create_partition_id(table, until)`
  (every partition up to the one holding the value, by splitting `pmax`),
  `drop_partition_time` / `drop_partition_id(table, retention, keep_table, retention_schema, dry_run)`
  (retention once, without touching `part_config`), `partition_gap_fill(table, dry_run)`
  (split partitions wider than the interval), `dump_partitioned_table_definition(table)`
  (PARTITION BY clause, `create_partition` call and `UPDATE part_config`), `config_cleanup(table)`.
- Session table `partman.partman_result` holds the rows of these procedures; `SET @partman_quiet = 1`
  keeps the result set from being sent.
- Internal: retention moved from `_maintain_one` to `_retention_apply`, shared with `drop_partition_*`;
  `build.sh` builds `sql/views/` and rewrites views for `--definer`.
- Tests: 13 new files, `test-event-scheduler.sh` also checks that the analyze row has a run id and
  names yesterday's partition, `test-upgrade.sh` covers 0.3.0 to 0.4.0 and the chain from 0.2.0
  (fixtures `tests/fixtures/mysql_partman--0.2.0.sql` and `--0.3.0.sql`).
- Docs: `docs/mysql_partman.md` now matches the behaviour (`run_analyze` takes one argument,
  `check_unique` output, `partitions` view has no `is_current`, `status` columns, `drop_partition_*`
  errors, `partman_result`), the parity matrix and the test inventory are updated.

## 0.3.0 (2026-11-10)

BREAKING CHANGES

- `part_config.retention_keep_table` now defaults to 1 (archive expired partitions
  with EXCHANGE instead of dropping them). Existing rows keep their value; set
  `retention_keep_table = 0` where dropping is wanted.
- `part_config.last_run_at` is renamed `maintenance_last_run`.
- Table changes need `updates/mysql_partman--0.2.0--0.3.0.sql`, applied before the
  new install file. The install file refuses to run on the old layout, and the
  update script refuses to run twice.
- `run_maintenance_table(table, dry_run)` is now `run_maintenance_table(table, analyze, dry_run)`.
  Pass `NULL` for `analyze`: `run_maintenance_table('a.b', NULL, TRUE)`.
- `maintenance_last_run` is set to `NULL` when a table's run fails (it was left untouched).
- `part_settings.maintenance_wait` is now the pause in seconds between tables.
- Intervals are stored in the normalized form `'<n> <unit>'` (singular), for
  example `daily` is stored as `1 day`.

NEW FEATURES

- `create_partition(table, column, interval, options JSON)`: the type comes from the column
  and the options set `premake`, `start_partition`, `offset_id`, `date_trunc_interval`,
  `automatic_maintenance`, `infinite_time_partitions`, `retention`, `retention_keep_table`,
  `retention_schema`, `retention_keep_index` and `maintenance_order`. Bad keys and values
  raise `partman: ...` errors naming the key. `create_parent` is a wrapper over it.
- `infinite_time_partitions = 0` premakes from `MAX(control)`; an empty table gets nothing.
- `maintenance_order`: tables run lowest first, `NULL` last, then schema and name.
- `part_log.run_id`: one id per `run_maintenance` / `run_maintenance_proc` /
  `run_maintenance_table` call, shared by its rows.
- `run_maintenance_proc(wait, analyze)`: the same work as `run_maintenance()` with a pause
  between tables.
- A dry run also returns the plan as a result set (`action`, `statement`, `message`).
- Sub-day intervals: `minute` and `hour` (and the alias `hourly`) on DATETIME
  columns. Boundaries align to the interval since midnight (`15 minute` gives
  :00/:15/:30/:45, `6 hour` gives 00/06/12/18); intervals must divide 1440 minutes.
  Partition names are `pYYYYMMDD_HHMISS`.
- Plural units for every unit and the alias `quarterly` (`3 month`).
- New `part_config` columns: `offset_id`, `date_trunc_interval`, `infinite_time_partitions`,
  `pmax_repair_max_rows`, `retention_keep_index`, `maintenance_order`,
  `analyze_new_partition`, `long_trx_threshold`; `part_log.run_id`;
  `control_type` widened to 64.
- Read-only servers: `run_maintenance`, `run_maintenance_proc` and `run_maintenance_table`
  return at once on `read_only` or `super_read_only` while the setting `skip_read_only`
  is `on`, logging one `skipped` row.
- Long-transaction pre-check: a table is skipped (`skipped` row with the processlist id and
  the age) while a transaction older than `long_trx_threshold` seconds holds a metadata lock
  on it, found through `performance_schema.metadata_locks`, `threads` and `INNODB_TRX`.
  0 disables it; any failure of the check is silent.
- `pmax_repair_max_rows` is enforced with a bounded count: above it, an `alert` and no reorganize.
- INSTANT columns: with `retention_keep_table = 1`, a table whose `TOTAL_ROW_VERSIONS` is above 0
  (MySQL refuses `EXCHANGE PARTITION`) gets an `alert` and no retention; premake still runs.
- `retention_keep_index = 0` drops the archive table's secondary indexes (the primary key stays).
- Archive names over 64 characters become `<table prefix>_<8 hex of SHA2('schema.table', 256)>_<partition>`.
- Interrupted archives resume: an empty archive table is reused, one filled by an interrupted
  `EXCHANGE` only needs the `DROP PARTITION`, and one with rows next to a partition with rows
  logs an `error` for that partition and the run goes on.
- ANALYZE of the partition that stopped being current, after new partitions were created
  (argument `p_analyze`, then `analyze_new_partition`, then the setting `analyze`), logged as
  action `analyze`. The statement returns a result set; events discard it, and clients need
  `CLIENT_MULTI_RESULTS` (the `mysql` client has it).
- `part_log` purge by `log_retention_days` (0 keeps everything): one `DELETE ... LIMIT 10000`
  at the end of `run_maintenance` and `run_maintenance_proc`.
- Test runner starts the containers with `performance_schema=ON`. New tests: read-only, long
  transaction, instant column, `retention_keep_index`, archive name length, archive resume,
  log purge, ANALYZE and event scheduler (event every second, schedule restored).

FIXES

- The README said `event_scheduler` is off by default; it is ON since MySQL 8.0 (OFF in RDS and
  Aurora parameter groups).
- Tests: hourly, 10 and 15 minute, `2 week`, `2 month` and boundary cases (month
  end, leap day, year end, Monday week start, midnight, retention across midnight);
  `tests/shell/test-upgrade.sh` upgrades a 0.2.0 install and compares the layout
  with a fresh install.

## 0.2.0 (2026-11-10)

NEW FEATURES

- Source split into one file per object under `sql/`; `build.sh` assembles
  `dist/mysql_partman--<VERSION>.sql`, with an optional `--definer 'user@host'`.
- `VERSION` file and `partman.version()`.
- `partman.part_settings` table (`maintenance_wait`, `analyze`, `skip_read_only`,
  `log_retention_days`, `default_premake`) and the `_setting()` function.
- `create_parent` uses the `default_premake` setting when `p_premake` is NULL.
- Test suite: a TAP library in SQL (`tests/tap/tap.sql`, schema `tap`), a docker
  matrix runner (`tests/run.sh`), `tests/run-local.sh` for an existing server, and
  a GitHub Actions workflow (`.github/workflows/test.yml`) with one job per image
  (MySQL 8.0.39, 8.4, latest).
- Tests for weekly, monthly, quarterly and yearly time partitions, id intervals of
  1000000 and above 2^32 (BIGINT and BIGINT UNSIGNED), retention by DROP and by
  EXCHANGE (same schema, `retention_schema`, id tables), `max_partitions_per_run`,
  error isolation between tables and concurrent runs.

## 0.1.0 (2026-11-10)

First cut.

NEW FEATURES

- `partman.part_config` and `partman.part_log`.
- `create_parent`: time partitions on DATE/DATETIME columns and id partitions on
  integer columns, with `RANGE COLUMNS` and a `pmax` catch-all. Adopts existing
  `RANGE COLUMNS` layouts.
- `run_maintenance` and `run_maintenance_table`: premake by splitting an empty
  `pmax`, alert and repair when rows are found in `pmax`, retention by
  `DROP PARTITION` or `EXCHANGE PARTITION` into an archive table.
- Dry run that logs the planned statements.
- `lock_wait_timeout` with retry on lock wait timeout and deadlock.
- Hourly event `run_maintenance_event`.
- Docker test harness for MySQL 8.0.39, 8.4 and latest.
