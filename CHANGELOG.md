# Changelog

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
