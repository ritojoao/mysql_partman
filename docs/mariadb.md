# MariaDB support

## Status

MariaDB 10.11 and 11.4 are supported and tested in CI with the same test suite as MySQL. Expect a few differences from MySQL (see "Known differences").

Measured by CI (GitHub Actions, images `mariadb:10.11` and `mariadb:11.4`):

- the install file installs without changes;
- every test file runs (291 files: 222 in `tests/*.sql` and 69 in `tests/shell/*.sh`) and 0 assertions fail. The same
  files run on MySQL 8.0.39, 8.4 and latest. Some assertions are skipped on MariaDB and still count as passing (see
  "What the suite skips on MariaDB").

On 2026-12-09, `MPM_IMAGES=mariadb:11.8 tests/run.sh` (server 11.8.10-MariaDB) ran 245 files and passed 6831 assertions
with 0 failures. This was a local run; `mariadb:11.8` is not in the CI matrix.

In `.github/workflows/test.yml` the MariaDB images are in the same matrix as the MySQL images: a failure on any of
them fails the build.

## Install

There is one install file for both servers: `dist/mysql_partman--1.2.0.sql`. There is no MariaDB variant; the few
differences are handled by runtime branches (see "How the code branches"). Install it with the `mariadb` client the
same way as with `mysql`.

`event_scheduler` must be ON if you use the installed event. The MariaDB image starts with it OFF (MySQL 8 has it ON),
and `tests/run.sh` starts MariaDB containers with `--event-scheduler=ON`.

To run the suite on MariaDB:

```
MPM_IMAGES=mariadb:11.4 tests/run.sh
```

For an image whose name starts with `mariadb`, `tests/run.sh` exports `MPM_CLIENT=mariadb` and
`MYSQLDUMP=mariadb-dump`, passes `MARIADB_ROOT_PASSWORD` and starts the server with `--event-scheduler=ON`.

## Known differences

1. **Views and privileges.** On MySQL, `information_schema.PARTITIONS` is filtered by the privileges of the caller. An
   account that has only SELECT on `partman.status` and `partman.partitions` sees `partitions` and `premade` as 0, no
   partition names and no rows in `partman.partitions` for tables it has no privilege on. On MariaDB the table is not
   filtered by the caller, so the same account sees partition names and counts of every managed table through the two
   views. The table names and settings in the views come from `part_config` and are visible on both servers. If the
   partition layout is sensitive, do not grant SELECT on these views to accounts that should not see it on MariaDB.
   The four assertions in `tests/shell/test-view-privileges.sh` that check the filtering run through `eq_mysql` and
   are skipped on MariaDB.
2. **Long-transaction pre-check.** The check joins `performance_schema.metadata_locks`, `performance_schema.threads`
   and `information_schema.INNODB_TRX`. It needs `performance_schema` ON and the instrument
   `wait/lock/metadata/sql/mdl` enabled. MariaDB ships that instrument disabled, so by default the check finds
   nothing. It does not fail: the query runs under a `CONTINUE HANDLER` that ignores errors, so when the check cannot
   run, maintenance goes on as if no long transaction were found. To use the check on MariaDB, enable the
   instrument, for example
   `UPDATE performance_schema.setup_instruments SET ENABLED = 'YES' WHERE NAME = 'wait/lock/metadata/sql/mdl'`.
   mysql_partman does not enable the instrument itself. The test containers start MariaDB with
   `--performance-schema-instrument='wait/lock/metadata/sql/mdl=ON'`, so the pre-check is tested there; the two
   tests skip only when the instrument is off.
3. **Generated column as the control column.** MariaDB refuses a primary key that includes a generated column
   ("Primary key cannot be defined upon a generated column"), and partitioning needs the control column in every
   unique key. A table whose primary key has to include a generated control column cannot be partitioned on MariaDB,
   so the generated-column control pattern is MySQL-only. `tests/test-generated-column.sql` is skipped entirely.
4. **`bin/dump_partition.sh`.** The script reads the dump tool from the `MYSQLDUMP` environment variable (default
   `mysqldump`); on MariaDB 11.x images the tool is `mariadb-dump`, so set `MYSQLDUMP=mariadb-dump`. When the tool
   reports itself as MariaDB's, the script leaves out `--set-gtid-purged=OFF`, which MariaDB's tool rejects. `MYSQL`
   names the client binary the same way.
5. **Lock wait timing.** With `lock_wait_timeout = 1`, 3 attempts and two 1 s sleeps, giving up on a locked table took
   about 5 s on MySQL and 9 s on MariaDB. The test accepts 3-8 s on MySQL and 3-11 s on MariaDB
   (`tests/shell/test-lock-retry.sh`). The comment in the test explains it as ALTER TABLE waiting on the metadata
   lock more than once per attempt on MariaDB; that is a reading, not a measurement. Plan for longer waits on
   MariaDB when you set `lock_wait_timeout` and `lock_retries`.

Other behavior that differs, each handled in the code or the tests:

- `super_read_only` and `innodb_read_only` do not exist on MariaDB. The read-only check reads them through dynamic SQL
  on MySQL only and treats them as 0 on MariaDB. `read_only` is still checked.
- There is no Group Replication on MariaDB and no `@@GLOBAL.server_uuid`. The Group Replication role stays NULL.
- Tables partitioned by `SYSTEM_TIME` (system versioning) are refused with a clear message.
- MariaDB shows a `BINARY(16)` bound in `PARTITION_DESCRIPTION` as a quoted string when the 16 bytes are valid utf8
  (0x00, 0x0A, 0x0D and 0x5C written as `\0`, `\n`, `\r` and `\\`, the quote doubled) and as `_binary 0x...`
  otherwise; MySQL always shows hex. `_bin_bound_hex` reads both forms, so uuid7 and uuid1 control columns work on
  MariaDB.
- The instant-column check reads `INNODB_TABLES.TOTAL_ROW_VERSIONS`, which MariaDB does not have; the check only runs
  when that column exists.
- `information_schema_stats_expiry` exists on MySQL 8 only. `_bounds` sets it to 0 and restores it on MySQL and
  leaves it alone on MariaDB.
- `UNIX_TIMESTAMP` ends at 2038-01-19 on MariaDB before 11.5 and in 2106 from 11.5. A `TIMESTAMP` or
  `range_unix_timestamp` bound past the limit is refused.
- MariaDB reports integer display widths (`int(11)`); the epoch message strips the width on MariaDB.
- `JSON_OBJECT` keeps insertion order on MariaDB; `dump_partitioned_table_definition` writes the keys in the order
  MySQL stores them, so both servers print the same text.

## What the suite skips on MariaDB

A skipped assertion still counts in the plan and is reported as a passing line `ok N - description # SKIP mariadb:
reason`. The plan counts are the same on MySQL and MariaDB.

| File | What is skipped | Reason |
|---|---|---|
| `tests/test-generated-column.sql` | the whole file (38 assertions) | MariaDB refuses a primary key on a generated column |
| `tests/test-instant-column.sql` | the assertions that depend on instant-column row versions | no `INNODB_TABLES.TOTAL_ROW_VERSIONS`; INSTANT columns do not block EXCHANGE |
| `tests/test-skip-reason.sql` | 1 assertion | no Group Replication, no `@@GLOBAL.server_uuid` |
| `tests/shell/test-read-only.sh` | 4 assertions | no `super_read_only` variable |
| `tests/shell/test-view-privileges.sh` | 4 assertions | `information_schema.PARTITIONS` is not filtered by the caller's privileges |
| `tests/shell/test-dry-run-commands.sh` | 3 assertions (the `spirit` command line) | the Spirit tool needs MySQL 8.0 or later |
| `tests/shell/test-least-privilege.sh` | 2 assertions (the long-transaction pre-check), only when `performance_schema` or the `mdl` instrument is off | the pre-check needs the instrument; the test containers enable it |
| `tests/shell/test-long-trx.sh` | the file, only when `performance_schema` or the `mdl` instrument is off (the check is on the instrument, not on the server) | the pre-check needs the instrument; the test containers enable it |
| `tests/shell/test-upgrade.sh`, `test-upgrade-functional.sh`, `test-upgrade-script.sh` | the whole plan of each | the released fixtures are MySQL dumps and cannot load on MariaDB |

`tests/shell/test-lock-retry.sh` is not skipped; it uses a wider time window on MariaDB (see "Known differences").

## How the code branches

`_server_flavor()` exists (`sql/functions/_server_flavor.sql`). It returns `'mariadb'` when `VERSION()` contains
`MariaDB` and `'mysql'` otherwise. `_server_version()` (`sql/functions/_server_version.sql`) returns the server version
as an integer: 8.0.39 gives 80039, 11.4.2-MariaDB gives 110402. A leading `5.5.5-` (the MariaDB replication prefix, as
in `5.5.5-10.11.6-MariaDB`) is removed first, so that gives 101106.

The install refuses to run on an unsupported server: `_guard()` in `sql/guards.sql` reads `VERSION()` inline and fails
with `partman: requires MySQL 8.0+ or MariaDB 10.11+` on MariaDB below 10.11 and on MySQL below 8.0. It cannot call
`_server_version()`, which does not exist yet on a fresh install.

The version check is a lower bound only. A newer server installs without a warning. Only the versions in the CI matrix of
`.github/workflows/test.yml` are tested in CI: MariaDB 10.11 and 11.4; MySQL 8.0.39, 8.4 and `latest`
(a floating tag; it pulled 26.10.0 on 2026-12-08).

The guard also refuses a session whose `sql_mode` contains `ORACLE` (MariaDB; it changes the `CREATE PROCEDURE`
grammar) or `NO_BACKSLASH_ESCAPES` (it changes string literals such as `'\\1'`), with `partman: install needs a
sql_mode without ORACLE and NO_BACKSLASH_ESCAPES`. Routines keep the `sql_mode` of the session that creates them, so
install from a session with the default mode. MariaDB `sql_mode=ORACLE` is not supported.

There is one install file. Where a server lacks something, the code branches at run time on `_server_flavor()`:

- `_bounds`: `information_schema_stats_expiry` (MySQL only).
- `_run_maintenance`: `super_read_only`, `innodb_read_only` and the Group Replication role (MySQL only).
- `check_unique`: the `information_schema.STATISTICS.EXPRESSION` column (MySQL only).
- `_create_partition`: the `spirit` column of the `dry_run` result is NULL on MariaDB (spirit needs MySQL 8.0+); integer display width in the epoch message (MariaDB only); refusal of `SYSTEM_TIME`
  partitioning.

A stored routine that names a system variable the server does not know fails at `CREATE`. Where that applies, the
variable is read through dynamic SQL (`PREPARE`) that runs only on the server that has it, so the same file installs
on both.

## Writing a test that runs on both

A test file has the same plan on both servers. Helpers for a statement or assertion that cannot run on MariaDB:

SQL tests (`tests/tap/tap.sql`):

| Helper | Effect |
|---|---|
| `tap.is_mariadb()` | 1 on MariaDB, 0 on MySQL |
| `tap.skip(desc, reason)` | one passing `# SKIP reason` result on every server |
| `tap.skip_mariadb(n, reason)` | on MariaDB the next `n` assertions run but are reported as passing `# SKIP mariadb: reason`; nothing on MySQL |
| `tap.mysql_only_set(assignment)` | `SET SESSION assignment` on MySQL only, for variables MariaDB lacks |
| `tap.set_recursion_depth(n)` | sets `cte_max_recursion_depth` on MySQL and `max_recursive_iterations` on MariaDB |
| `tap.exec_mysql(sql)`, `tap.exec_mariadb(sql)` | run a statement (as dynamic SQL) on one server only |

Shell tests (`tests/lib.sh`): `skip desc reason` prints a passing `# SKIP` line; `is_mariadb` asks the server;
`eq_mysql desc have want reason` is `eq` on MySQL and a skip with `mariadb: reason` on MariaDB.

Give a skip a reason that names the MariaDB difference.

## Features MariaDB has that are not used yet

- `CREATE OR REPLACE PROCEDURE/FUNCTION`: shorter installs, but `DROP ... IF EXISTS` already works on both; low value.
- `DROP PARTITION IF EXISTS`, `ADD PARTITION IF NOT EXISTS`: idempotent maintenance retries.
- `EXCHANGE PARTITION ... WITHOUT VALIDATION`: skips the row scan when the data is known to fit.
- `CONVERT PARTITION ... TO TABLE`: archive in one step.
- `INTERVAL` and `AUTO` partitioning: in MariaDB 11.8 both exist only as `PARTITION BY SYSTEM_TIME INTERVAL ... AUTO` (checked on `mariadb:11.8`; `RANGE ... INTERVAL` and `RANGE ... AUTO` are syntax errors). Such a table reports `SYSTEM_TIME` in `information_schema.PARTITIONS`, so `create_parent` refuses it like any other system-time table.
- Native `UUID` type (10.7+): a possible uuid7 route; `BINARY(16)` bounds already round trip (`_bin_bound_hex`).

## History

This page began as a survey of what would break on MariaDB 11.4. The runner and test helpers were added first, then
the install was fixed (MySQL-only variables read through dynamic SQL, JSON handling, `server_uuid`). The suite was then
made portable in two steps, and the last step removed the remaining failures (generated-column test, `dump_partition`
client names, lock wait window). The CI runs described under "Status" are the current state; the earlier failure counts
are not kept.
