# mysql_partman

[![test](https://github.com/ritojoao/mysql_partman/actions/workflows/test.yml/badge.svg)](https://github.com/ritojoao/mysql_partman/actions/workflows/test.yml)

mysql_partman is a partition manager for MySQL, written in pure SQL (stored procedures, functions, views and one
EVENT). It is for DBAs and developers who run time-series or id-ranged tables on MySQL and want partitions created
ahead of the data and expired on schedule. Think of it as pg_partman for MySQL: it follows the model of
[pg_partman](https://github.com/pgpartman/pg_partman), the PostgreSQL extension, adapted to what MySQL can do.

## Why

MySQL has native partitioning but no maintained tool to run it day to day. Doing it by hand goes wrong in
predictable ways:

- Nobody adds the next partition, and inserts fail or pile up in `pmax`.
- Retention is a manual `DROP PARTITION`, run late or against the wrong range.
- `pmax` collects rows, and splitting it later rewrites them.
- Moving a live table onto partitions means one blocking copy, or a hand-written batch job.

mysql_partman registers a table once and then keeps the layout ahead of the data, applies retention, and logs
every statement it runs.

## Features

- Time partitions (second to year) and integer id partitions, with `premake` partitions kept ahead of the data.
- Control columns: `DATE`, `DATETIME`, `TIMESTAMP` (with a stored time zone), integer epoch columns, and
  integer `id` columns. `BINARY(16)` UUID columns (v7, experimental, and v1) and
  text columns that hold a time are supported too.
- `HASH` and `KEY` subpartitions under the managed partitions.
- Retention by `DROP` or by `EXCHANGE` into an archive table, optionally in another schema.
- Adopts a table that is already partitioned, including layouts with no `pmax` and `LIST` layouts.
- Partitions a table that already has rows: one blocking copy (`allow_copy`) or batched online copy
  (`partition_data_proc`), plus the way back (`undo_partition`, `undo_partition_proc`). Rows that already wait in `pmax`
  can be drained with row locks only through a staging table (`"method": "stage"`, 0.8.0).
- Dry run for maintenance and for `create_partition`: the plan is returned and written to `part_log`; the
  `create_partition` dry run also prints the `ALTER` and ready-made gh-ost, pt-online-schema-change and spirit lines.
- Inspection procedures (`show_partitions`, `check_default`, `check_unique`, and others) and the views
  `partman.partitions` and `partman.status`.
- Manual procedures for one-off work: backfill, gap fill, retention once, `dump_partitioned_table_definition`.
- Lock wait retry, a maintenance lock between runs, and a log table with a retention of its own.
- An optional least-privilege definer account and an archive dump tool in `bin/`.

The full list and the status of each pg_partman feature is in [docs/parity.md](docs/parity.md).

## Requirements

- MySQL 8.0 or 8.4. CI runs the suite on `mysql:8.0.39`, `mysql:8.4` and `mysql:latest`.
- MariaDB 10.11 or 11.4 (experimental until 1.0.0). CI runs the suite on both images; see [docs/mariadb.md](docs/mariadb.md) for the known differences.
- An account that can create the `partman` schema and alter the managed tables.
- `event_scheduler = ON` if you use the installed event. It is ON by default in MySQL 8.0, but OFF in the default
  RDS and Aurora parameter groups.
- With the binary log on, an account without `SUPER` needs `log_bin_trust_function_creators = 1` before the
  install (error 1419 otherwise).

Notes for RDS, Aurora, Cloud SQL and Azure are in [docs/managed_services.md](docs/managed_services.md).

## Install

The install file is committed in `dist/`:

```bash
mysql -u root -p < dist/mysql_partman--0.9.0.sql
```

This creates the `partman` schema. Running it again keeps the tables and the event and replaces the routines and
views. To remove everything: `DROP DATABASE partman;`. Upgrading from an older version needs the update files
first; see [docs/upgrading.md](docs/upgrading.md). Developers rebuild the install file with `./build.sh`.

## Quickstart

```sql
CREATE DATABASE IF NOT EXISTS app;

CREATE TABLE app.events (
  id         BIGINT NOT NULL AUTO_INCREMENT,
  created_at DATETIME NOT NULL,
  payload    JSON,
  PRIMARY KEY (id, created_at)
);

CALL partman.create_partition('app.events', 'created_at', '1 day', '{"premake": 4}');
```

The call adds the current day, four days ahead and a `pmax` catch-all partition. Look at the result:

```sql
CALL partman.show_partitions('app.events', 'DESC');
SELECT table_name, premade, premake, last_status, errors_24h FROM partman.status;
```

Run maintenance by hand, and set a retention of 90 days (expired partitions are archived by default):

```sql
CALL partman.run_maintenance();
UPDATE partman.part_config SET retention = '90 day' WHERE table_schema = 'app' AND table_name = 'events';
```

To go back to a plain table, keeping all rows (one blocking copy):

```sql
CALL partman.undo_partition('app.events', 0);
```

More in [docs/quickstart.md](docs/quickstart.md).

## Scheduling maintenance

The install creates an hourly event that calls `partman.run_maintenance()`. It needs `event_scheduler = ON`
(on RDS and Aurora, set it in the parameter group). To change the schedule use `ALTER EVENT`. Or skip the event and
call `run_maintenance()` from cron. On replicas, events replicated from the primary are disabled, so only the
primary runs them. Runs are serialized, and a failure on one table is logged while the run moves on to the next.
See [Scheduling](docs/mysql_partman.md#scheduling) and [docs/replication.md](docs/replication.md).

## Documentation

| Page | What it covers |
|---|---|
| [docs/README.md](docs/README.md) | Index of the documentation by purpose. |
| [docs/quickstart.md](docs/quickstart.md) | Install to first managed table in a few minutes. |
| [docs/usage.md](docs/usage.md) | Long-form usage guide: options, layouts, maintenance, retention, settings. |
| [docs/mysql_partman.md](docs/mysql_partman.md) | Reference for every object in the `partman` schema. |
| [docs/mysql_partman_howto.md](docs/mysql_partman_howto.md) | Worked examples. |
| [docs/cookbook.md](docs/cookbook.md) | Operational recipes: change interval, restore, pause, failover, uninstall. |
| [docs/faq.md](docs/faq.md) | Short answers. |
| [docs/troubleshooting.md](docs/troubleshooting.md) | Operator runbook: symptom, check and fix. |
| [docs/upgrading.md](docs/upgrading.md) | Upgrading with the update files and `bin/upgrade.sh`. |
| [docs/migrate_to_partman.md](docs/migrate_to_partman.md) | Partitioning a table that already has data, and the way back. |
| [docs/monitoring.md](docs/monitoring.md) | Views, queries and alerts. |
| [docs/replication.md](docs/replication.md) | Replicas, failover and Group Replication. |
| [docs/concurrency.md](docs/concurrency.md) | Locks, metadata locks, online schema change tools and backups. |
| [docs/managed_services.md](docs/managed_services.md) | RDS, Aurora, Cloud SQL and Azure. |
| [docs/mariadb.md](docs/mariadb.md) | MariaDB support: status, known differences, what the suite skips. |
| [docs/architecture.md](docs/architecture.md) | How the pieces fit and which DDL runs. |
| [docs/best_practices.md](docs/best_practices.md) | MySQL partitioning practices behind the design. |
| [docs/pg_partman_comparison.md](docs/pg_partman_comparison.md) | Map from pg_partman to mysql_partman. |
| [docs/parity.md](docs/parity.md) | Item-by-item gap matrix against pg_partman. |
| [docs/scope.md](docs/scope.md) | What is in, what is out, and what each release delivered. |
| [docs/testing.md](docs/testing.md) | The test suite. |
| [docs/development.md](docs/development.md) | Development rules and the work plan. |
| [docs/release.md](docs/release.md) | Release checklist and `bin/release-check.sh`. |

## Coming from pg_partman

[docs/pg_partman_comparison.md](docs/pg_partman_comparison.md) maps pg_partman objects and settings to their
mysql_partman equivalents and explains where MySQL forces a different design.
[docs/parity.md](docs/parity.md) lists every pg_partman item with a status: done, partial, open or not planned.

## Testing

The suite needs Docker. It starts one container per image, one at a time, and removes it at the end:

```bash
tests/run.sh
MPM_IMAGES="mysql:8.4" tests/run.sh
```

Tests are TAP files written in SQL, plus shell tests for cases that need a second session.
`tests/run-local.sh -h HOST -P PORT -u USER [-p PASSWORD]` runs them against an existing server (it drops the
schemas `t`, `t_archive` and `tap`). `tests/lint.sh` checks the SQL rules. CI runs lint, shellcheck and the matrix
on GitHub Actions. See [docs/testing.md](docs/testing.md).

## Project status

Version 0.8.0 is the latest release (see the releases page for the install file of each version). The project is pre-1.0 and has not been used in
production. The API may still change before 1.0. See [CHANGELOG.md](CHANGELOG.md) and
[docs/scope.md](docs/scope.md).

## Contributing and security

See [CONTRIBUTING.md](CONTRIBUTING.md) and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md). To report a vulnerability,
follow [SECURITY.md](SECURITY.md) and do not open a public issue.

## License

Apache License 2.0, see [LICENSE](LICENSE) and [NOTICE](NOTICE). mysql_partman follows the design of
[pg_partman](https://github.com/pgpartman/pg_partman) (PostgreSQL License). Commercial support and consulting around
the project are allowed by the license.
