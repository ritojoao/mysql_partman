# Development guide and work plan

How to work on mysql_partman, and the task breakdown per milestone. Read
[architecture.md](architecture.md) and [testing.md](testing.md) first. The
contents of each release are summarised in the release history of [scope.md](scope.md); the status of each
pg_partman item is in [parity.md](parity.md).

## Ground rules

- Pure SQL in `sql/`, one object per file. Shell only for the build, the test
  runner and optional tools in `bin/`.
- Public behaviour is defined by [mysql_partman.md](mysql_partman.md). Code and
  reference change together.
- Every feature comes with a test file; every bug fix with a test that fails
  without it. A task is done when `tests/run.sh` is green on the whole matrix.
- Never start a table copy from scheduled maintenance.
- No DEFINER clause, no `SET GLOBAL`, nothing needing SUPER.
- Internal objects start with `_`.
- Messages raised to the caller start with `partman: `.
- All dynamic SQL goes through `_exec` (DDL) so it is logged, retried and
  dry-runnable. Identifiers are quoted with `_qi`.
- Queries on `information_schema.PARTITIONS` that cast `PARTITION_DESCRIPTION`
  must wrap the cast in `CASE WHEN <table filter> THEN CAST(...) END`: MySQL may
  evaluate the cast on other tables' rows before filtering, and strict mode turns
  that into an error.
- Stored functions cannot run dynamic SQL. Anything that reads a user table or
  runs DDL is a procedure.

## Running the tests

Docker is required. The suite starts one container at a time (about 900 MB),
named `mpm-<image>`, and removes it afterwards. Never touch containers without
that prefix.

```bash
tests/run.sh
MPM_IMAGES="mysql:8.4" tests/run.sh
```

On Windows the suite runs inside WSL:

```bash
MSYS_NO_PATHCONV=1 wsl -d Ubuntu -- bash -c 'cd /mnt/c/path/to/mysql_partman && bash tests/run.sh'
```

## Release checklist

1. `VERSION` bumped; `CHANGELOG.md` has the section.
2. `updates/mysql_partman--<previous>--<new>.sql` exists if any table changed.
3. `./build.sh` output committed in `dist/`.
4. Full matrix green, including the upgrade test.
5. Reference "since" markers and the scope parity matrix updated.
6. Tag `v<version>`.

## Tasks per milestone

Tasks are sized so that one person (or one coding agent) can finish one in a
sitting. Tasks inside a milestone run in order unless marked independent.

### M1 — 0.2.0 Foundations

Status: done.

| # | task | output |
|---|---|---|
| 1.1 | Split `sql/partman.sql` into `sql/header.sql`, `sql/tables/*.sql`, `sql/functions/*.sql`, `sql/procedures/*.sql`, `sql/events/*.sql` with no behaviour change. Add `VERSION` (0.2.0) and `build.sh` (`--definer`, output `dist/mysql_partman--<version>.sql`). Add `partman.version()`. Delete `sql/partman.sql`. | build produces an install file equivalent to the old one plus `version()` |
| 1.2 | `part_settings` table with the defaults in the reference; internal `_setting(name)` function; `create_parent` uses `default_premake`. | table, function |
| 1.3 | TAP library `tests/tap/tap.sql` as specified in testing.md, with a self-test `tests/test-tap.sql`. | library |
| 1.4 | New runner: `tests/run.sh` builds, starts each image, installs twice, installs tap, runs `tests/test-*.sql` then `tests/shell/test-*.sh`, parses TAP, summary, exit code. `tests/run-local.sh`. | runner |
| 1.5 | Port the existing cases from `tests/cases.sh` to TAP files: `test-install`, `test-time-daily`, `test-pmax-repair`, `test-id-10` (with exchange retention), `test-dry-run`, `test-adopt-range-columns`, `test-create-parent-rejections`; shell: `test-lock-retry.sh`, `test-concurrent-run.sh`. Remove `tests/cases.sh`. | same 66 assertions or more, in TAP |
| 1.6 | New coverage with no new features: `test-time-weekly`, `test-time-monthly`, `test-time-quarterly`, `test-time-yearly`, `test-id-1000000`, `test-id-bigint`, `test-time-retention-drop`, `test-time-retention-keep-table`, `test-time-retention-schema`, `test-id-retention`, `test-max-partitions`, `test-settings`. Fix any bug found, with the test. | test files |
| 1.7 | `.github/workflows/test.yml` matrix; `CHANGELOG.md`; README install section points to `dist/`. | CI, docs |

### M2 — 0.3.0 Maintenance engine parity

Status: done.

| # | task |
|---|---|
| 2.1 | `updates/mysql_partman--0.2.0--0.3.0.sql` and table source: new `part_config` columns (`offset_id`, `date_trunc_interval`, `infinite_time_partitions`, `pmax_repair_max_rows`, `retention_keep_index`, `maintenance_order`, `analyze_new_partition`, `long_trx_threshold`), rename `last_run_at` to `maintenance_last_run`, `retention_keep_table` default 1, `part_log.run_id`. Upgrade test `tests/shell/test-upgrade.sh`. |
| 2.2 | Sub-day intervals: `minute`, `hour` in `_parse_interval`, `_time_add`, `_time_floor`, `_time_name` (`pYYYYMMDD_HHMISS`); `quarterly` alias. Second intervals added in 0.7.0 (`test-interval-second`). Tests `test-time-hourly`, `test-time-10min`, `test-time-custom-2week`, `test-time-custom-3month`, `test-time-boundaries`. |
| 2.3 | `create_partition(table, control, interval, options)` with JSON option parsing and validation; `create_parent` becomes a wrapper. Options of this milestone: `premake`, `start_partition`, `offset_id`, `date_trunc_interval`, `automatic_maintenance`, `infinite_time_partitions`, retention keys, `maintenance_order`. Tests `test-create-partition-options`, `test-time-start-partition`, `test-time-date-trunc`, `test-id-offset`. |
| 2.4 | Maintenance: `infinite_time_partitions = 0` path, `maintenance_order`, `maintenance_last_run` (NULL on error), `run_id`, `run_maintenance_table(table, analyze, dry_run)` returning the plan as a result set in dry run, `run_maintenance_proc(wait, analyze)`, `maintenance_wait`. Tests `test-time-infinite`, `test-maintenance-order`, `test-run-maintenance-proc`. |
| 2.5 | Safety: `skip_read_only`; long-transaction pre-check via `performance_schema.metadata_locks` joined to `information_schema.INNODB_TRX` (skip silently when performance_schema is off); `pmax_repair_max_rows`; instant-column detection before EXCHANGE (`information_schema.INNODB_TABLES.TOTAL_ROW_VERSIONS > 0` on 8.0.29+, alert and skip). Tests `shell/test-read-only.sh`, `shell/test-long-trx.sh`, `test-instant-column`, extend `test-pmax-repair`. |
| 2.6 | `retention_keep_index = 0`; archive table name truncation to 64; resume of an interrupted archive; ANALYZE of the previous current partition; `part_log` purge. Tests `test-retention-keep-index`, `test-archive-name-length`, `test-log-purge`, `test-analyze`. |
| 2.7 | `shell/test-event-scheduler.sh`; docs and CHANGELOG; version 0.3.0. |

### M3 — 0.4.0 Inspection and manual operations

Status: done.

| # | task |
|---|---|
| 3.1 | Internal `_bounds(config_id, stats)` temp-table helper that decodes every partition's lower/upper bound (stats = 0 skips the row, size and index statistics); `show_partitions`, `show_partition_info`, `show_partition_name`; view `partitions`. Tests. |
| 3.2 | `check_default`, `run_analyze`, `check_unique`, view `status`. Tests. |
| 3.3 | `create_partition_time`, `create_partition_id`, `drop_partition_time`, `drop_partition_id`, `config_cleanup`. Tests. |
| 3.4 | `partition_gap_fill` with dry run; `dump_partitioned_table_definition`. Tests `test-time-gap-fill`, `test-id-gap-fill`, `test-dump-definition`. |
| 3.5 | Docs, CHANGELOG, version 0.4.0. |

### M4 — 0.5.0 Control types

Status: done. UUIDv7 stays experimental.

| # | task |
|---|---|
| 4.1 | `partition_method`, `epoch`, `has_pmax` columns and update script; `_bound_to_time` / `_time_to_bound` per method; planner uses them everywhere. No behaviour change for existing tables. |
| 4.2 | TIMESTAMP via `RANGE (UNIX_TIMESTAMP(col))`. Test `test-timestamp`. |
| 4.3 | Integer epoch (seconds, milliseconds, microseconds, nanoseconds). Tests `test-time-epoch-*`. |
| 4.4 | Adoption of `RANGE (TO_DAYS|TO_SECONDS|YEAR|UNIX_TIMESTAMP(col))`. Tests `test-adopt-*`. |
| 4.5 | `pmax: false` layouts with `ADD PARTITION`; `LIST COLUMNS` for id interval 1. Tests `test-no-pmax`, `test-id-list`. |
| 4.6 | UUIDv7 (experimental) behind a clear error on versions where bounds do not round-trip. Test `test-uuid7`. Docs, CHANGELOG, 0.5.0. |

### M5 — 0.6.0 Data movement

Status: done, tasks 5.1 to 5.5, released in 0.6.0. The generated command lines came later: gh-ost and pt-osc
in 0.7.0 (`dry_run` of `create_partition`), spirit in 0.9.0. The `max_lag` pause came in 0.9.0 as an external throttle flag
(`throttle_set`, `bin/throttle_on_replica_lag.sh`) plus load-aware options; an option named `max_lag` is still refused.

| # | task |
|---|---|
| 5.1 | `partition_data_proc` with a source table: keyset pagination on the primary key, batch transactions, partition creation ahead of each batch, `delete_source`, `batches`, `sleep`, position stored for resume, `partition_data_in_progress`. Tests `test-partition-data-source-time`, `-id`, `-resume`. |
| 5.2 | `partition_data_proc` without a source (drain `pmax`). Test `test-partition-data-pmax`. |
| 5.3 | `allow_copy` in `create_partition`. Test `test-create-partition-allow-copy`. |
| 5.4 | `undo_partition`, `undo_partition_proc`. Tests. |
| 5.5 | `docs/migrate_to_partman.md` (the three paths in full, plus migrating from yahoo partition manager and Zabbix scripts). CHANGELOG, 0.6.0. |

### M6 — 0.7.0 Sub-partitioning

Status: done, tasks 6.1 and 6.2, released in 0.7.0. Subpartitions are set with the `sub_partition_*` options of
`create_partition`; there is no `create_sub_parent`.

| # | task |
|---|---|
| 6.1 | `sub_partition_*` columns and `create_partition` options; adoption of subpartitioned layouts; 8192 accounting. Tests `test-subpart-hash`, `test-subpart-key`, `test-subpart-adopt`, `test-subpart-id`. Done. |
| 6.2 | Per-partition `DATA DIRECTORY` option for new partitions (`TABLESPACE` dropped: MySQL refuses shared tablespaces for partitioned tables). `test-data-directory`. Docs, CHANGELOG, 0.7.0. Done. |

### M7 — 0.8.0 Operations

Status: done, tasks 7.1 to 7.4, released in 0.8.0. Left: the checklist in `docs/managed_services.md` on real RDS, Aurora,
Cloud SQL and Azure instances (the read-only guard already tests `read_only`, `super_read_only`, `innodb_read_only` and a
non-PRIMARY Group Replication member).

| # | task |
|---|---|
| 7.1 | `bin/create_definer.sql`; `shell/test-least-privilege.sh` installs and runs everything as that account. |
| 7.2 | `bin/dump_partition.sh` with checksum and verified drop; test. |
| 7.3 | Group Replication primary check (done: `tests/replication/group.sh`); RDS/Aurora section verified against a real instance (manual checklist in `docs/`). |
| 7.4 | Exporter examples (`docs/monitoring.md`: sql_exporter and mysqld_exporter custom queries, alert rules). CHANGELOG, 0.8.0. |

### M8 — 0.9.0 and 1.0.0

Status: MariaDB 10.11 and 11.4 run the whole suite in CI (the MariaDB jobs are in the same matrix as the MySQL jobs and a failure fails the build; see [mariadb.md](mariadb.md)). `_server_flavor()` and `_server_version()` exist. Open: `CONVERT PARTITION ... TO TABLE`, `DROP PARTITION IF EXISTS`, the upgrade test from every release, 1.0.0 items.

| # | task |
|---|---|
| 8.1 | `_server_flavor()`; MariaDB 10.11 and 11.4 in the matrix (done); optional MariaDB paths (`CONVERT PARTITION ... TO TABLE`, `DROP PARTITION IF EXISTS`) are open. Status and known differences: [mariadb.md](mariadb.md). |
| 8.2 | Upgrade test from every released version. |
| 8.3 | Migration guides finalized, SECURITY.md, CONTRIBUTING.md, license, 1.0.0. |
