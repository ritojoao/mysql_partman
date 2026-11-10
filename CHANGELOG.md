# Changelog

## 0.2.0 (unreleased)

NEW FEATURES

- Source split into one file per object under `sql/`; `build.sh` assembles
  `dist/mysql_partman--<VERSION>.sql`, with an optional `--definer 'user@host'`.
- `VERSION` file and `partman.version()`.
- `partman.part_settings` table (`maintenance_wait`, `analyze`, `skip_read_only`,
  `log_retention_days`, `default_premake`) and the `_setting()` function.
- `create_parent` uses the `default_premake` setting when `p_premake` is NULL.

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
