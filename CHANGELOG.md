# Changelog

## 0.3.0 (unreleased)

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
- New `part_config` columns for the coming maintenance features: `offset_id`,
  `date_trunc_interval`, `infinite_time_partitions`, `pmax_repair_max_rows`,
  `retention_keep_index`, `maintenance_order`, `analyze_new_partition`,
  `long_trx_threshold`; `part_log.run_id`; `control_type` widened to 64.
- Tests: hourly, 10 and 15 minute, `2 week`, `2 month` and boundary cases (month
  end, leap day, year end, Monday week start, midnight, retention across midnight);
  `tests/shell/test-upgrade.sh` upgrades a 0.2.0 install and compares the layout
  with a fresh install.

## 0.2.0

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

## 0.1.0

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
