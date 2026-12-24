# Contributing

Thank you for helping. Bug reports, tests, documentation fixes and features are all welcome.
Everyone taking part follows the [code of conduct](CODE_OF_CONDUCT.md). The documentation index is [docs/README.md](docs/README.md).

## Before you start

- A bug: open an issue with the bug report form. It asks for the MySQL version (`SELECT VERSION()`), `SELECT partman.version()`, the
  `SHOW CREATE TABLE` of the table, its `partman.part_config` row and the `partman.part_log` rows of the
  failing run.
- A feature: open an issue first, with the feature request form. The scope and the parity matrix with pg_partman are in
  [docs/scope.md](docs/scope.md); the plan per milestone is in [docs/development.md](docs/development.md).
- A security problem: see [SECURITY.md](SECURITY.md); do not open a public issue.

## Layout

```
sql/            source, one object per file (tables, functions, procedures, views, events)
dist/           built install file, committed (built without --definer)
updates/        mysql_partman--<from>--<to>.sql, one per release (a placeholder when no table changes)
bin/            optional tools: create_definer.sql (least-privilege owner account), dump_partition.sh (archive dump)
tests/          test-*.sql (TAP in SQL), shell/test-*.sh, tap/ (the library), fixtures/ (old releases),
                lib.sh, run.sh (Docker), run-local.sh (existing server)
docs/           scope, architecture, reference, how-to, best practices, monitoring, managed services,
                replication, FAQ, testing, development, migration
release         docs/release.md (checklist), bin/release-check.sh (consistency check), .github/workflows/release.yml (tag only)
build.sh        assembles dist/mysql_partman--<VERSION>.sql; --definer 'user@host' adds a DEFINER
```

## Rules

The full list is in [docs/development.md](docs/development.md). The ones that matter most in review:

- Pure SQL in `sql/`. No DEFINER clause, no `SET GLOBAL`, nothing that needs SUPER.
- Scheduled maintenance never starts a table copy.
- Dynamic DDL goes through `_exec`, identifiers through `_qi`.
- Errors raised to the caller start with `partman: `.
- A feature comes with a test file, a bug fix with a test that fails without the fix.
- Behaviour and [docs/mysql_partman.md](docs/mysql_partman.md) change in the same pull request, and
  `CHANGELOG.md` gets a line.
- A table change needs an update script, a guard against the old layout and a case in
  `tests/shell/test-upgrade.sh`.
- A new file in `sql/tables` must be added to `TABLES` in `build.sh`; the build fails otherwise.

## Running the tests

`tests/run.sh` needs Docker. One container at a time, named `mpm-<image>`, removed afterwards.

```bash
./build.sh
tests/run.sh                         # MySQL 8.0.39, 8.4 and latest
MPM_IMAGES="mysql:8.4" tests/run.sh  # one image
tests/run-local.sh -h HOST -P PORT -u USER [-p PASSWORD]
                                     # an existing server; needs the mysql client. It drops the schemas
                                     # t, t_archive and tap and truncates the partman tables.
                                     # The shell tests also drop partman, u, tup and others, create and drop
                                     # users and use SET GLOBAL. Use a disposable server only.
```

On Windows run them inside WSL. How the tests are written is in [docs/testing.md](docs/testing.md).

## Pull requests

The pull request template has the checklist. In short:

- One subject per pull request, rebased on `main`.
- `tests/lint.sh` passes (CI also runs shellcheck on the shell scripts).
- `./build.sh` run and the `dist/` file committed with the source change.
- The whole matrix green; CI runs it again.
- Commit messages in the imperative, with the reason when it is not obvious.
