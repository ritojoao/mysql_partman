# Testing

pg_partman is trusted because every behaviour has a pgTAP test that runs on every
supported PostgreSQL version. mysql_partman follows the same model.

## Size and last full runs

293 test files (223 SQL, 70 shell) run in CI on MySQL 8.0.39, 8.4 and `mysql:latest`, and on MariaDB 10.11 and 11.4,
plus a simulated RDS, asynchronous replication and a two-node Group Replication cluster.
On 2026-12-08, `MPM_IMAGES=mysql:8.4 tests/run.sh` (8.4.13) passed 6817 assertions in 245 files.
On 2026-12-09, a local run (not in the CI matrix) of the same suite passed on `mysql:9` (9.7.4, 6817 assertions) and
`mariadb:11.8` (11.8.10, 6831 assertions), 245 files each, 0 failures.

## Why not myTAP

[myTAP](https://github.com/hepabolu/mytap) is the closest thing to pgTAP for
MySQL, but it has had no release since 2021, is untested on 8.4 and later, has no
`throws_ok`, and its partition assertions do not understand `RANGE COLUMNS`.
mysql_partman ships a small TAP library of its own in `tests/tap/tap.sql`. Its
function names follow pgTAP so the tests read the same.

## Layout

```
tests/
  tap/tap.sql            the TAP library (schema `tap`)
  test-*.sql             one behaviour per file, single session
  shell/test-*.sh        cases that need two sessions or a server restart
  run.sh                 matrix runner (docker)
  run-local.sh           run against an already running server
  lib.sh                 helpers for the shell cases
  shell/crash-lib.sh     helpers for shell/test-crash-*.sh (own server, SIGKILL, restart)
```

## TAP library

Schema `tap`, installed by the runner, never in production.

| procedure | meaning |
|---|---|
| `tap.plan(n)` | declare the number of assertions |
| `tap.ok(condition, description)` | |
| `tap.is(have, want, description)` | compared as strings; NULL equals NULL |
| `tap.isnt(have, want, description)` | |
| `tap.matches(have, regexp, description)` | |
| `tap.query_is(sql, want, description)` | runs `sql`, which must return one value |
| `tap.is_empty(sql, description)` | `sql` returns no rows |
| `tap.lives_ok(sql, description)` | |
| `tap.throws_ok(sql, pattern, description)` | fails unless `sql` raises an error whose message matches `pattern` |
| `tap.has_partition(schema, table, partition, description)` | |
| `tap.hasnt_partition(schema, table, partition, description)` | |
| `tap.partitions_are(schema, table, csv, description)` | exact ordered list of names |
| `tap.partition_bound_is(schema, table, partition, bound, description)` | `PARTITION_DESCRIPTION` |
| `tap.partition_count_is(schema, table, n, description)` | |
| `tap.partition_rows_is(schema, table, partition, n, description)` | exact, counts with `PARTITION (p)` |
| `tap.has_table` / `tap.hasnt_table(schema, table, description)` | |
| `tap.log_count_is(table, action, status, n, description)` | rows in `partman.part_log` since `tap.plan` |
| `tap.set_now(datetime)` | `SET timestamp` for the session, so `NOW()` is fixed |
| `tap.diag(message)` | |
| `tap.finish()` | prints the plan line and fails on a count mismatch |
| `tap.is_mariadb()` | true on MariaDB |
| `tap.skip(description, reason)` | a passing `# SKIP` result |
| `tap.skip_mariadb(n, reason)` | on MariaDB the next `n` assertions run but are reported as passing `# SKIP mariadb: reason`; nothing on MySQL |
| `tap.mysql_only_set(assignment)` | `SET SESSION assignment` on MySQL only (for variables MariaDB lacks) |
| `tap.set_recursion_depth(n)` | `cte_max_recursion_depth` on MySQL, `max_recursive_iterations` on MariaDB |
| `tap.exec_mysql(sql)` / `tap.exec_mariadb(sql)` | run `sql` (prepared) on that server only |

A skipped assertion still counts in the plan, so counts are equal on both servers; never weaken an assertion on MySQL.
Shell tests use `skip` and `is_mariadb` from `tests/lib.sh`. The three upgrade tests report their whole plan as
`# SKIP mariadb` (released fixtures cannot load there). `MYSQLDUMP` names the dump tool for `test-dump-partition.sh`
(`mariadb-dump` on MariaDB; the runners set it).

Each assertion prints `ok N - description` or `not ok N - description` followed
by `# have: ... want: ...` lines. Output is valid TAP 12, so `prove` can consume
it; the runner does not require `prove`.

## Anatomy of a test

```sql
-- tests/test-time-daily.sql
CALL tap.plan(9);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 4);

CALL tap.partitions_are('t', 'events', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'initial layout');
CALL tap.partition_bound_is('t', 'events', 'p20261110', '''2026-11-11 00:00:00''', 'first bound');

CALL tap.set_now('2026-11-12 03:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'events', 'p20261116', 'premake advanced two days');
...
CALL tap.finish();
```

Rules:

- Every file uses its own schema or drops what it creates. The runner recreates
  schema `t` and `t_archive` and truncates `partman.part_config` and
  `partman.part_log` before each file. DDL cannot be rolled back in MySQL, so
  there is no `BEGIN ... ROLLBACK` wrapper as in pgTAP.
- Time is simulated with `tap.set_now`, never with real sleeps. pg_partman tests
  compute expectations from `CURRENT_TIMESTAMP`; fixing the clock is simpler and
  makes month-end, year-end and leap-day cases explicit.
- A test file checks the plan at the top; a wrong plan count is a failure.
- Cases that need a second connection (lock waits, concurrent maintenance,
  long-transaction pre-check, read-only server, event scheduler firing) are shell
  scripts in `tests/shell/` that emit TAP using `lib.sh`.

## Test hooks

`_load_check` can read the server load from the session variables `@partman_test_threads_running`,
`@partman_test_history_length` and `@partman_test_applier_queue`, so that a test can force a pause. They work only
while the setting `test_hooks` in `partman.part_settings` is `on`. The installer seeds it `off`, so on a real install
a session with just `EXECUTE` cannot fake a low load; only an account that can write `part_settings` can turn it on.
`tests/tap/reset.sql`, which `tests/run.sh` runs before every test file, sets it `on`. A test that sets the variables
needs nothing more; a shell test that installs a fresh `partman` must run `UPDATE partman.part_settings SET value =
'on' WHERE name = 'test_hooks'` itself (none does today). `_test_hooks_on()` is the one helper that reads the setting.

## Running

```bash
tests/run.sh                                  # full matrix, one container at a time
MPM_IMAGES="mysql:8.4" tests/run.sh           # one image
MPM_TESTS="tests/test-time-*.sql" tests/run.sh
tests/run-local.sh -h 127.0.0.1 -P 3306 -u root   # disposable server only: DROPs t, t_archive, tap, partman, u, tup and others
```

The runner builds `dist/` first, installs it twice (idempotency check), installs
`tap`, runs every file, prints a per-image summary and exits non-zero on any
failure or plan mismatch. Containers are named `mpm-<image>` and removed at the end.

`MPM_TAG=<tag>` appends the tag to the container name (`mpm-mysql-8-4-<tag>`), so two suites in two
checkouts can run at the same time without removing each other's container. Shell tests receive the
container name as their first argument, so they need no change.

```bash
MPM_TAG=ops MPM_IMAGES="mysql:8.4" tests/run.sh
```

`MPM_MEMORY` sets the memory limit of the container (default `2g`). With 900 MB, MySQL 8.4 and later were
killed by the kernel (OOM) in `test-cov-plain-helpers.sql`, which creates 8000 partitions after the earlier files.

`shell/test-least-privilege.sh` replaces schema `partman` with a build made with `--definer` and
installs the normal build again when it ends (also on failure); it sets
`log_bin_trust_function_creators` for its duration and restores it. It overwrites `dist/` with the
normal build at the end, which is the same file as the committed one.

Matrix:

| image | why |
|---|---|
| `mysql:8.0.39` | oldest supported |
| `mysql:8.4` | LTS |
| `mysql:latest` | current release (26.10 on 2026-11-14: no `MD5()` or `SHA1()`, `EXPLAIN` prints a tree by default) |
| `mariadb:10.11`, `mariadb:11.4` | MariaDB support; see [mariadb.md](mariadb.md); the test containers enable the `wait/lock/metadata/sql/mdl` instrument, so the long-transaction pre-check is tested there |

Two more images were run locally with the full suite, outside the CI matrix. On 2026-12-09, `mariadb:11.8` (server
11.8.10-MariaDB) passed 6831 assertions in 245 files and `mysql:9` (server 9.7.4) passed 6817 assertions in 245 files,
both with 0 failures (`MPM_IMAGES="mariadb:11.8 mysql:9" tests/run.sh`, one image at a time). They are not a support
promise.

CI (GitHub Actions) runs the same script with one job per image. A failure on any image, MySQL or
MariaDB, fails the build.

## Source and replica test

`tests/replication/run.sh <image>` is the only test that runs two servers. It starts a source and a replica of the
same image on a private network, joins them with GTID replication (MySQL: `SOURCE_AUTO_POSITION = 1`; MariaDB:
`MASTER_USE_GTID = slave_pos`), makes the replica read-only (`super_read_only` on MySQL, `read_only` on MariaDB) and
installs `dist/` on the source only. It prints TAP (48 assertions) and exits non-zero on any failure or plan
mismatch. It proves, for every claim marked "tested" in [replication.md](replication.md):

- the `partman` tables, routines and event reach the replica, and the event there is `SLAVESIDE_DISABLED` /
  `REPLICA_SIDE_DISABLED` and never runs;
- `create_parent`, `run_maintenance` (premake), retention by `DROP PARTITION` and `partition_data_proc` on the source
  leave the replica with the same partitions (name and bound), the same rows per partition, the same
  `CHECKSUM TABLE`, and the same `part_config` and `part_log` row counts;
- `run_maintenance()` on the read-only replica does not raise and changes nothing in the data, the layout or the
  configuration;
- at the end the replica SQL and IO threads run, `Last_SQL_Errno` and `Last_IO_Errno` are 0 and the GTID sets are equal.

```bash
tests/replication/run.sh mysql:8.4                                  # one image at a time, ROW
BINLOG_FORMAT=STATEMENT tests/replication/run.sh mariadb:11.4       # ROW (default), STATEMENT or MIXED
MPM_REPLICATION_IMAGE=mysql:8.4 tests/run-local.sh -h 127.0.0.1 -u root   # opt-in addition to a local run
```

The default `tests/run.sh` and `tests/run-local.sh` never start it. CI runs it as the job `replication`, one job per
image and `binlog_format` (the same five images; `ROW`, `STATEMENT`, `MIXED`).

Resources: two servers at once, each limited to 900 MB, swap included (`MPM_REPL_MEMORY` changes it; the image must be present, `MPM_REPL_PULL=1` pulls it) with
`innodb_buffer_pool_size = 128M`, so plan for about 2 GB free. Run one image at a time on a small machine.
`MPM_REPL_TAG=<tag>` appends the tag to the names, so two copies can run side by side.

Cleanup: the script creates the containers `mpm-repl-src` and `mpm-repl-rep` (`--rm`, data in the image's anonymous
volume) and the network `mpm-repl-net`, and nothing else. An `EXIT` trap removes exactly those: `docker rm -fv` for
the containers (which removes their anonymous volumes) and `docker network rm`, also after a failure. It never runs a
prune. If a container or network with these names already exists when it starts (a killed earlier run), it stops and
says how to remove it by hand instead of touching it.

With `STATEMENT`, the purge of `part_log` (`DELETE ... ORDER BY ... LIMIT`) is flagged unsafe by the server; the test
prints the number of such lines in the source log as information and relies on the `CHECKSUM TABLE` and row-count
assertions to show that the replica did not diverge. InnoDB Cluster multi-primary, Galera and the online schema
change tools are not covered.

`tests/replication/group.sh [image]` (default `mysql:8.4`) starts two Group Replication nodes in single-primary mode
(containers `mpm-gr-*`, own network, removed on exit) and checks that maintenance runs on the primary and replicates,
that a secondary skips without error, and that maintenance follows a primary switch. It is not part of `tests/run.sh`; CI runs it as the `group-replication` job.

`tests/replication/rds.sh <image>` starts one server set up the way an RDS or Aurora instance is (binary log on,
`log_bin_trust_function_creators=0`, event scheduler `OFF`) with a master user `admin` that has the RDS master
privileges and no `SUPER` (container `mpm-rds`, removed on exit). It checks that the restrictions are real (`SET GLOBAL`
refused with error 1227), that the install fails with error 1419 until the parameter is set, that every routine gets the
master user as definer, that the maintenance event never runs, and that `create_parent`, `run_maintenance` and the
`status` view work for the master user (15 assertions, MySQL and MariaDB). It simulates the restrictions only, not a real
managed instance; see [managed_services.md](managed_services.md). CI runs it as the `rds-simulation` job.

## Test inventory and the mapping to pg_partman

The tables map each group of pg_partman's pgTAP suite to its counterpart here.
File names mirror pg_partman where the case is the same.

### Core (pg_partman `test/test-*.sql`)

| pg_partman | mysql_partman | status |
|---|---|---|
| `test-time-daily.sql` | `test-time-daily.sql` | done |
| `test-time-weekly.sql` | `test-time-weekly.sql` | done |
| `test-time-monthly.sql`, `-quarterly`, `-yearly` | `test-time-monthly.sql`, `test-time-quarterly.sql`, `test-time-yearly.sql` | done |
| `test-time-hourly.sql`, `test-time-10min.sql`, `-30sec` | `test-time-hourly.sql`, `test-time-10min.sql`, `test-interval-second.sql` (`10 second` and `1 second`: name format with seconds, grid, premake, maintenance with a moved clock, `max_partitions_per_run` guard, retention, routing of rows, `show_partition_name`, gap fill, adoption, dump, refusals) | done (0.7.0) |
| `test-time-custom-*.sql` (e.g. 100 years, 2 weeks) | `test-time-custom-2week.sql`, `test-time-custom-3month.sql`, `test-interval-100-years.sql` (36: `100 years`, names and bounds centuries ahead, premake from the calendar year, bounds up to year 9900, refusal past the `DATETIME` range with the exact message, interval grammar) | done |
| `test-time-daily-start-partition`, `-date-trunc` | `test-time-start-partition.sql`, `test-time-date-trunc.sql` | done |
| `test-time-infinite.sql` | `test-time-infinite.sql` (both values of `infinite_time_partitions`) | done |
| `test-time-epoch-*.sql` | `test-time-epoch-seconds.sql`, `-milliseconds`, `-microseconds`, `-nanoseconds` (40 assertions each: exact integer bounds, session at -03:00 and +09:00, retention drop and exchange, pmax repair, manual create and drop, gap fill, `infinite_time_partitions = 0`, show_*, views, dump) | done |
| `test-id-10.sql`, `test-id-100.sql`, bigint | `test-id-10.sql`, `test-id-1000000.sql`, `test-id-bigint.sql` | done |
| `test-id-offset.sql` | `test-id-offset.sql` | done |
| `test-id-list-*.sql` | `test-id-list.sql` (54 assertions: `LIST COLUMNS` per id, `ADD PARTITION ... VALUES IN`, premake from the highest id, retention by drop and exchange with value + 1, dry run, show_*, views, create/drop by id, gap fill, dump, check_default, adoption, refusals) | done |
| `test-subpart-*.sql`, `test-data-directory.sql` | `test-subpart-hash.sql` (57: HASH on a time table, premake, rows per subpartition, views, retention, manual create and drop, keep_table refusals, dump, `partition_data_proc`, `undo_partition_proc`), `test-subpart-key.sql` (19), `test-subpart-adopt.sql` (16), `test-subpart-id.sql` (14), `test-data-directory.sql` (`partition_data_directory`: validation, recording, the removed `partition_tablespace` refused, an unusable directory refused with nothing created, dump; it does not need `innodb_directories`) | done |
| `test-id-gap-fill.sql`, `test-time-gap-fill.sql` | same names | done |
| `test-uuid-*.sql`, `test-text-*.sql` | `test-uuid7.sql`, `test-uuid-variants.sql`, `test-text-time.sql` | done |
| `test-*-retention*.sql` | `test-time-retention-drop.sql`, `test-time-retention-keep-table.sql`, `test-time-retention-schema.sql`, `test-id-retention.sql`, `test-retention-keep-index.sql` | done |
| `test-retention-archive-failure.sql` (59) | `retention_keep_table = 1` failure paths: an archive name taken by a table of another structure (EXCHANGE refused, the later partitions are still archived, exact `part_log` rows, `maintenance_last_run` NULL), `retention_schema` naming an unknown database, a failure in the middle of three expired partitions (the third is still archived) and the second run that finishes them, the archive indexes with `retention_keep_index = 0` (new archive and an archive filled by an interrupted `EXCHANGE`, both lose their secondary indexes), a dry run in the failing setup | 0.9.0 |
| `test-*-drop-partition*.sql` | `test-drop-partition-time.sql`, `test-drop-partition-id.sql` | done |
| `test-drop-partition-args.sql` (12) | `drop_partition_time` and `drop_partition_id`: `p_dry_run` 2, 5 and -1 refused with `dry_run must be 0, 1 or NULL`; 0, 1 and NULL run | 0.9.0 |
| `test-drop-partition-options.sql` (52) | `drop_partition` with JSON options: `{}` equals the positional call, `retention`, `dry_run`, `keep_table` with `keep_index` true, false and absent, `reference_timestamp` (later and earlier than now, last partition kept), id table, refusals (unknown key, bad bool, bad timestamp, unmanaged, no retention), the two positional procedures unchanged, `p_keep_table` 2 and -1 refused | 0.9.0 |
| `test-*-undo*.sql` | `test-undo-partition-time.sql` (52), `test-undo-partition-id.sql` (23): `undo_partition` and `undo_partition_proc` | done |
| `test-dump-definition.sql` | `test-dump-definition.sql` | done |
| `test-*-template*`, `-inherit-*`, `-constraint-cols`, `-publication`, `-privileges` | no counterpart (n/a features) | |

### Procedures (pg_partman `test/test_procedure`)

| pg_partman | mysql_partman | status |
|---|---|---|
| `test-time-procedure-source-table-part*.sql` | `test-partition-data-source-time.sql` (40) | done |
| `test-id-procedure-source-table-part*.sql` | `test-partition-data-source-id.sql` (25) | done |
| `test-*-procedure-default-part*.sql` | `test-partition-data-pmax.sql` (34) | done |
| `test-partition-data-stage.sql` (81) | `partition_data_proc` `method` `stage`: time and id partitions, stop and resume in phase out and in phase in, position JSON, other method and other staging table refused on resume, existing and custom staging table, triggers refused unless `allow_triggers`, composite key, duplicate key on copy back, refusals, uuid7 binary key refused | 0.8.0 |
| `test-partition-data-analyze.sql` (29) | `partition_data_proc` option `analyze`: absent, false and 0 write no `analyze` row; true and 1 write one `ANALYZE TABLE` row after the last batch; invalid values and an unknown `dry_run` key refused; a run stopped by `batches` writes none, the resumed run that finishes writes one; pmax drain with both methods | 0.9.0 |
| `test-partition-data-ignored-columns.sql` (31) | `partition_data_proc` and `undo_partition_proc` option `ignored_columns`: extra column on the source or the target, a column on each side, destination default, still refused without the option; unknown name, control column, primary key column, non-array value, a JSON null element, an empty, comma or 65-character name and a run without a source table refused | 0.9.0 |
| `test-partition-data-no-upper-bound.sql` (6) | `partition_data_proc` with `batch_interval` on a `LIST COLUMNS` table with a hole: the run stops with "no partition with an upper bound holds the value" in both orders, nothing copied, the source keeps its rows | 0.9.0 |
| `test-partition-data-async.sql` (60) | `partition_data_async`, `partition_data_async_cancel`, `partition_data_async_run` and `_async_worker`: enqueue and refusals (also the option combinations that `partition_data_proc` refuses, and a table with `undo_in_progress`), a run that drains pmax, a bounded job resumed over several runs, empty queue, cancel (pending, running, done, unknown), a stale running job taken over, a failed job and the lock released, the event created disabled |
| `test-partition-data-throttle.sql` (53) | `partition_data_proc` options `max_threads_running`, `max_history_length`, `max_applier_queue`, `max_wait`: limits far above the load change nothing; while the setting `test_hooks` is `on` (`tests/tap/reset.sql` turns it on before every test file; the installer seeds it `off`) the server value is replaced by the session variables `@partman_test_threads_running`, `@partman_test_history_length` and `@partman_test_applier_queue` (read by `_load_check`) to force a pause: after `max_wait` seconds the call returns with no row moved, the position and the `paused:` log row kept, and a later call resumes and finishes; `max_wait` 0 does not sleep; history length, applier queue and pmax drain; invalid values refused; `max_wait` alone is accepted (it bounds the pause on the throttle flag) | 0.9.0 |
| `test-undo-partition-throttle.sql` (39) | the same four options in `undo_partition_proc`: limits far above the load change nothing; forced pause with `max_wait` 0 (and 1 after a first batch) moves no row, keeps the undo marker and logs `paused:`; a later call finishes, one case per limit; invalid values refused; `max_wait` alone is accepted (it bounds the pause on the throttle flag) | 0.9.0 |
| `test-throttle.sql` (75) | the external throttle flag: `throttle_set`, `throttle_clear`, `throttle_status`, validation, an expired row counts as off, `_load_check` reads the flag whatever limits are given, and `partition_data_proc` and `undo_partition_proc` pause with the flag on (`max_wait` 0 and 1), log `paused: throttled: ...`, and resume once it is cleared; with the setting `test_hooks` off the `@partman_test_*` variables are ignored and with it on they are honoured again (4 assertions) |
| `test-partition-data-interval.sql` (64) | `partition_data_proc` option `batch_interval`: one day per call in ASC and DESC with an empty day skipped (counts per partition, position, batches logged), an id table, `delete_source`, refusals (no source table, `method` `stage`, invalid value, `batch_size`, epoch control column), a run resumed in the other mode refused, default still moves by rows | 0.9.0 |
| `test-partition-data-names.sql` (30) | `partition_data_proc` `method` `stage` with awkward names: the same table name in two schemas drained side by side, a table name with a dot, a 64-character table name (staging name cut to 64), ordinary name keeps `<table>_pmax_stage` | 0.9.0 |
| `test-*-procedure-undo-part*.sql` | `test-undo-partition-time.sql`, `test-undo-partition-id.sql` | done |
| `test-*-run-maintenance-proc*.sql` | `test-run-maintenance-proc.sql` | done |
| resume after interruption | `test-partition-data-resume.sql` (39) | done |
| `p_order` ASC / DESC | `test-partition-data-order.sql` (`order` option: rows moved after a limited number of batches in ASC and DESC, resume in both orders, a different order on resume refused, bad value refused, DESC refused for the pmax drain) | done (0.7.0) |

### Background worker (pg_partman `test/test_bgw`)

| pg_partman | mysql_partman | status |
|---|---|---|
| BGW runs maintenance on schedule | `shell/test-event-scheduler.sh`: event fires and maintains | done |
| BGW settings | `test-settings.sql` | done |

### Non-superuser (pg_partman `test/test_nonsuperuser`)

| pg_partman | mysql_partman | status |
|---|---|---|
| install and run as a limited role | `shell/test-least-privilege.sh` | done |

### MySQL-specific cases with no pg_partman counterpart

| file | covers | status |
|---|---|---|
| `test-install.sql` | objects exist, `version()`, reinstall keeps data | done |
| `test-create-parent-rejections.sql` (18) | every validation error, including a MariaDB table partitioned by `SYSTEM_TIME` (one skip on MySQL) | done |
| `test-adopt-range-columns.sql` | adopting an existing layout | done |
| `test-pmax-repair.sql` | rows in `pmax`: alert, repair, threshold, far-future guard | done |
| `test-dry-run.sql` | plan logged, nothing changed | done |
| `test-run-maintenance-dry-run.sql` (6) | dry run of a table with `partition_data_in_progress` or `undo_in_progress`: one `skipped` row with a run_id, layout and `maintenance_last_run` unchanged | 0.9.0 |
| `test-drop-partition.sql` (5) | `_drop_partition` called with `p_dry_run` NULL: a real run, partitions dropped, lock `partman.maintenance` free afterwards | 0.9.0 |
| `test-batch-range.sql` (6) | `_batch_range` refuses size 0, NULL and negative with `partman: batch size must be at least 1` (errno 1644); a size of 2 still pages | 0.9.0 |
| `test-max-partitions.sql` | 8192 and per-run limits | done |
| `test-time-boundaries.sql` | month end, leap day, year end, week start | done |
| `test-maintenance-order.sql` | order and error isolation | done |
| `test-log-purge.sql` | `log_retention_days`: run_maintenance, _proc, _schema, dry run, one table, value above 999999, a failing purge logs an alert (20 assertions) | done |
| `test-instant-column.sql` | EXCHANGE refused, alert logged | done |
| `shell/test-lock-retry.sh` | metadata lock, retry, give up | done |
| `shell/test-examples.sh` | every script under `examples/` runs without error and cleans up | 0.9.0 |
| `shell/test-fix-docs-queries.sh` (10) | the SQL printed in `tiered_storage.md`, `monitoring.md` and example 05 runs and finds what the text says | 1.2.0 |
| `shell/test-fix-docs-cutover-recovery.sh` (5) | the recovery in `troubleshooting.md` for a crashed cutover with writes before the rollback ends with every row | 1.2.0 |
| `shell/test-lint-set-rules.sh` (15) | static: `tests/lint.sh` fails with `file:line` on `SET sql_log_bin` (any case, with SESSION, `@@SESSION.`, backticks or inside a multi-assignment), `SET PERSIST`, `SET PERSIST_ONLY` and `@@PERSIST.`, and ignores the same text in comments and string literals; runs on a copy of `sql/` | done |
| `shell/test-docs-log-reference.sh` (4) | static: every action passed to `_log` or `_exec` in `sql/procedures/` is in `docs/log_and_errors.md`, and no action listed there is gone | 0.9.0 |
| `shell/test-docs-error-reference.sh` (3) | static: the leading text of every `CALL _fail('...')` in `sql/procedures/` and every `SIGNAL ... 'partman: ...'` in `sql/` is in `docs/log_and_errors.md`; an `ALLOWLIST` variable holds messages built dynamically | 0.9.0 |
| `shell/test-fail-message-length.sh` (3) | static, no database: no `CALL _fail(...)` in `sql/procedures/` is over 128 characters at worst case (9 for `partman: `, the quoted literals, 64 per name-like variable such as `v_col`, 20 per other variable or function); an `ALLOWLIST` variable holds calls that are over only for 64-character names, each with a reason; the check is also tried on a 140-character literal | 0.9.0 |
| `shell/test-guard-version-sync.sh` (7) | static, no database: the version check in `sql/guards.sql` and in the 0.8.0 to 0.9.0 update script is identical after whitespace squeezing; all three version parsers (both guards and `_server_version`) apply the `5.5.5-` prefix rule | 0.9.0 |
| `shell/test-docs-reference-complete.sh` (14) | static, no database: `docs/mysql_partman.md` names every public routine, `part_config` and `part_log` column, setting key, view and option key found in `sql/`, and documents no routine that is gone; this file names every test file; the 0.8.0 to 0.9.0 update script has the server version message and the sql_mode message of `sql/guards.sql` (also in `docs/log_and_errors.md`); `docs/mariadb.md` states the real test file counts; the parameter names in the `CALL partman.x(p_a, p_b)` lines of the reference match the declared parameters in `sql/procedures/` | 0.9.0 |
| `test-maintenance-event-definition.sql` (73) | `maintenance_event_definition`: exact `CREATE EVENT` text for the default, a schema and every option, quoting of a schema with a quote and a backtick, every validation error; `run_maintenance_schema`: two schemas with one managed table each, only the one asked for is maintained (partition lists and `part_log`), unknown schema is a no-op, NULL refused | 0.9.0 |
| `shell/test-maintenance-event-definition.sh` (18) | runs the returned `event_sql` with the client and checks `information_schema.EVENTS` (name, interval, status, definer, body) for a plain schema, a schema with a quote and a backtick and a disabled event with a DEFINER; running it twice is harmless; the events are dropped on exit | 0.9.0 |
| `shell/test-throttle-script.sh` (26) | `bin/throttle_on_replica_lag.sh` with a stub client, no server: lag rules over several channels, odd lag text kept out of the SQL, the flag owned only when its reason starts with `throttle_on_replica_lag: `, client error on stderr, `SHOW SLAVE STATUS` fallback, `--dry-run`, option file order, a missing or empty option value exits 64 | 0.9.0 |
| `shell/test-long-trx.sh` | pre-check skips the table | done |
| `shell/test-concurrent-run.sh` | second run skips | done |
| `shell/test-schema-lock-wait.sh` (16) | while another session holds `partman.maintenance`, `run_maintenance` skips at once but `run_maintenance_schema` waits, then runs with no `skip` row; with `schema_lock_wait` 0 it skips at once; `999999` and `99999999` are accepted (capped at 3600 s); `maintenance_wait` 999999 returns without waiting | 0.9.0 |
| `shell/test-concurrent-data.sh` (14) | a second `partition_data_proc` or `undo_partition_proc` is refused while one runs; the running copy finishes, marker cleared, lock released; `partition_data_async` is refused while another session holds the async queue lock; `run_maintenance_table` skips a table whose `partman_data_<id>` is held (`skipped` row, no partition added) | done |
| `shell/test-stage-concurrent.sh` (8) | the stage drain of `pmax` runs while a second session inserts single rows: no row lost or duplicated, staging table dropped, late rows left in `pmax` are drained by one more call, no `error` in `part_log` | 0.8.0 |
| `test-create-partition-allow-copy.sql` (37) | `allow_copy`: first and last partition, premake, 8191 limit, pmax false, list, uuid7, epoch, refusals | done |
| `test-long-statement.sql` (8) | statements over 64 KB are logged and executed (`LONGTEXT`) | done |
| `test-scale-many-partitions.sql` (71) | one hourly table with 1000 partitions: one premake statement for the whole gap, names and bounds in order, rows per partition, `show_partitions`, the views and the dump (clause over 64 KB) see all of them, retention drops 600 in one statement, a second run changes nothing, the 8192 guard refused by configuration with the exact alert | 0.9.0 |
| `test-scale-long-lists.sql` (16) | partition lists past 64 KB outside premake: `create_partition_time` over 1200 hours in statements of 400, maintenance up to 2259 partitions, retention drops 2253 in one statement, logged statements cut at 16000 characters | 0.9.0 |
| `shell/test-read-only.sh` | no-op on a read-only server, `skip_read_only` off, one `skipped` row | done |
| `test-archive-name-length.sql` | archive names over 64 characters: prefix, hash, stable | done |
| `test-archive-resume.sql` | interrupted archive: empty one reused, one with rows never overwritten | done |
| `test-scale-retention-archive.sql` (70) | `retention_keep_table = 1` at volume: 150 partitions from one `REORGANIZE`, 120 archived in one run (table, row and log counts), `retention_keep_index = 0`, `retention_schema`, pre-existing archive tables (empty, with rows, after an interrupted `EXCHANGE`) with the run going on after the refused one, dry run of `drop_partition_time`, a second full run that changes nothing | 0.9.0 |
| `test-analyze.sql` (18) | ANALYZE of the previous current partition, setting, column and argument precedence | done |
| `shell/test-event-scheduler.sh` | the event fires every second and maintains, with `analyze` on: the analyze row has a run id and names yesterday's partition; schedule restored | done |
| `test-create-parent-wrapper.sql` | `create_parent` as a wrapper over `create_partition` | done |
| `test-create-partition-options.sql` | every option key and its validation | done |
| `test-maintenance-isolation.sql` | an error in one table does not stop the others | done |
| `test-scale-many-tables.sql` (41) | one `run_maintenance` over 60 managed tables (40 daily, 20 id): partition counts per table by aggregated queries, premake after five days, one `run_id` for all 60, no error or alert, the `status` view, idempotent second run, retention on 10 tables after thirty days, one table dropped behind partman's back logged as an error while the other 59 are maintained | 0.9.0 |
| `test-generated-column.sql` (43) | control column is a `STORED` generated column (`DATE` from a `DATETIME`, `INT` from an expression): create_parent, premake, rows per partition, retention by drop and by exchange; nullable and outside-the-primary-key refusals; `DEFAULT CURRENT_TIMESTAMP` and `DEFAULT (expr)` values survive `partition_data_proc` and `undo_partition_proc` | gap vs pg_partman |
| `test-async-resume-cap.sql` (11) | async worker: a pending job runs with `resumes` 0, a job left `running` is taken over with `resumes` 1 and logged as such, a `running` job with `resumes` at 3 is set `failed` without a run, the row stays in pmax, the failure is logged and the lock is free | 0.9.0 |
| `test-review-r6.sql` (14) | async worker picks the pending job with the fewest runs first, a failed job is not run again and the worker lock is free after it, `partition_data_proc` and `undo_partition_proc` refuse while the other has not finished, a NULL from `time_decoder` fails at creation, adoption with a text encoder refuses a bound that differs only in case | 0.9.0 |
| `test-migrate-zabbix.sql` (15) | the Zabbix steps of the migration guide: refusals of a signed `INT` and of `RANGE (clock)`, rebuild, adoption without pmax with Zabbix names kept, premake, insert past the last bound, retention without archive tables | 0.9.0 |
| `test-mixed-case-names.sql` (23) | backtick-quoted schema, table and column names with mixed case, a space or a dash: part_config as typed, partitions, premake, retention by exchange (archive name with a space) and drop, exact quoted statements in `part_log` | gap vs pg_partman |
| `test-partition-name-comma.sql` (11) | a partition named `p20261109,p20261110` on an adopted table: retention drops (and archives) exactly that partition, the real `p20261109` and `p20261110` after it stay; the dry-run statement quotes one name | 0.7.0 |
| `shell/test-view-privileges.sh` (18) | an account with `SELECT` on `partitions` and `status` only: it reads both, sees the name of managed tables but no partitions (control: with `SELECT` on the table they show), cannot read `part_config` or `part_log`, cannot call `create_parent`, `run_maintenance` or `drop_partition_time`; account removed | 0.7.0 |
| `test-datetime-string.sql` (15) | `datetime_string`: day, month and hour names, default unchanged, five refusals, maintenance, `show_partition_name`, dump, `part_config` | 0.7.0 |
| `test-odd-identifiers.sql` (96) | hostile but legal identifiers (quote, backslash, `LIKE` wildcards, reserved words, 64 characters, digit and `$`, accents, space, dots, backticks, a colliding pair) through `create_partition`, `run_maintenance`, retention, the `status` view and `undo_partition` | 0.7.0 |
| `test-drop-partition-in-progress.sql` (15) | `drop_partition_time`, `partition_gap_fill` and `create_partition_time` refuse a table with `undo_in_progress` or `partition_data_in_progress` set (dry runs too, where they exist), nothing changes, the locks are free after; they work when the flags clear; `pmax_repair_max_rows` at the BIGINT UNSIGNED maximum does not break `run_maintenance_table` or a dry run of `partition_gap_fill` | 0.9.0 |
| `test-async-cancel-unmanaged.sql` (3) | `partition_data_async_cancel` for a job whose table left `part_config`: the job is cancelled and the newest `part_log` message names the table | 0.9.0 |
| `test-async-config-removed.sql` (8) | `config_cleanup` and `undo_partition` cancel a pending or running `part_async_queue` job of the table (`table no longer managed`); `keep_config` leaves the job; `partition_data_async` accepts and runs a new job after re-registration | 0.9.0 |
| `test-check-default-errors.sql` (4) | `check_default` with an error that propagates (table no longer partitioned): the error is raised and the session's `Prepared_stmt_count` is unchanged, for the exact count and the probe | 0.9.0 |
| `test-handler-paths.sql` (9) | `lock_wait_timeout` of the caller restored when logging fails inside `run_analyze` (one table and all), `undo_partition` and `create_partition_time` (trigger on `part_log`) | 0.9.0 |
| `test-split-name.sql` (50) | `_split_name`: plain, quoted and mixed forms, dots and doubled backticks inside quoted names, refusals, parameter lengths | 0.7.0 |
| `test-subpart-key-text-uuid.sql` (24) | KEY subpartitions on the compact text, UUID v7 binary (two columns) and case-insensitive UUID v7 text layouts: creation, method, subpartition count per partition, premake, retention | 0.9.0 |
| `test-subpart-text-uuid.sql` (28) | HASH subpartitions on the text, UUID v7 and v1 binary, and UUID v7 text layouts: creation, subpartition count per partition, premake, retention | 0.7.0 |
| `shell/test-upgrade-functional.sh` (366) | managed tables still work after the update chain from fixtures 0.2.0 to 1.0.0 (then the 1.1.0 objects: part_export, export columns, new routines): config rows, premake, retention, views, `part_log`, row counts; on every layout the 0.9.0 objects work (settings `test_hooks` and `schema_lock_wait`, `throttle_set` and `throttle_clear` on `part_throttle`, columns `time_encoder` and `time_decoder` NULL) | 0.7.0 |
| `test-text-time.sql` (18) | `text_format`: bounds of the four formats, maintenance, retention, refusals, dump, adoption check | 0.7.0 |
| `test-custom-encoder.sql` (49) | custom time encoder (`time_encoder`, `time_decoder`, method `range_columns_custom`): snowflake `BIGINT` and base 36 `VARCHAR` tables, create-time checks and their refusals (including a value that does not fit the column, a text that grows past 40 characters once quoted, the exact error of the exclusive options, and functions that return NULL, bad text, a non-integer or an invalid datetime), names longer than 40 characters, `show_partition_name`, `check_default`, premake and maintenance, `partition_data_proc`, adoption with the bound check, views `partitions` and `status` | 0.9.0 |
| `test-server-flavor.sql` (7) | `_server_flavor`, `_server_version` (and its parsing rule on literals, with the `5.5.5-` prefix), `information_schema_stats_expiry` left unchanged by `run_maintenance` | 0.7.0 |
| `shell/test-upgrade-script.sh` (18) | `bin/upgrade.sh`: `--dry-run` order and no change, real upgrade 0.5.0 to current, "already at", exit 2 when not installed | 0.7.0 |
| `test-innodb-name.sql` (9) | `_innodb_name`: a name in InnoDB's filename encoding (plain, case kept, space `@0020`, dash `@002d`, `$ . #`, a BMP character `@20ac`; NULL for accented letters and characters outside the BMP), used by the instant-column check of retention | gap vs pg_partman |
| `test-no-default-schema.sql` (19) | the API called from a default schema that is neither `partman` nor the table's: everything works with qualified names, nothing is created in the schema the session sits in | gap vs pg_partman |
| `test-tap.sql` | the TAP library itself | done |
| `shell/test-dry-run-resultset.sh` (16) | dry run returns the plan as a result set, a real run none, a table skipped for an unfinished `partition_data_proc` is listed | done |
| `shell/test-least-privilege.sh` (53) | `bin/create_definer.sql`: the account has no administrative privilege; install as the owner with `build.sh --definer` (error 1419 named when the server does not trust function creators); an application user with only `EXECUTE` runs create_parent, create_partition, run_maintenance, retention drop, keep_table into the same and into a retention schema, ANALYZE, dry run, `show_partitions`, `check_default`, `drop_partition_time` and the views; the long-transaction pre-check works through `PROCESS` and `performance_schema` and degrades silently without `PROCESS`; a missing `ALTER` is logged with errno 1142 and the account name; the variant with grants per schema | done |
| `shell/test-dump-partition.sh` (38) | `bin/dump_partition.sh`: refusals (partitioned, missing, bad name, password option, usage, no connection), dry run changes nothing, dump with files and checksum, round trip restore with newline, quote, backslash, UTF-8 and NULL, damaged dump, truncated dump with a fresh checksum, missing row, tampered count, table changed since the dump (table kept every time), `--verify --drop`, one-run dump and drop uncompressed, empty table with `--defaults-file`, managed table refused | done |
| `shell/test-upgrade.sh` | 0.2.0 to 0.3.0 to 0.4.0 to 0.5.0 to 0.6.0 to 0.7.0 to 0.8.0 to 0.9.0 to 1.0.0 to 1.1.0 chain (206 assertions), 0.3.0 to 0.4.0, 0.4.0 to 0.5.0 and 0.5.0 to 0.6.0 direct (fixtures in `tests/fixtures/`, including `mysql_partman--0.4.0.sql`): guards (the 0.7.0 file refuses the 0.6.0 layout, the 0.6.0 file the 0.5.0 one), "already applied", data kept, new column defaults, layout equals a fresh install | done |
| `test-timestamp.sql` | `RANGE (UNIX_TIMESTAMP())` end to end: exact bounds, rows per partition, maintenance, retention drop and exchange, pmax repair, manual create/drop, gap fill, `TIMESTAMP(3)`, a `-03:00` table maintained from `+00:00` and `+09:00` sessions, session zone restored after an error; fixed offsets only (no time zone tables in the images) | done |
| `test-adopt-to-days.sql` (50), `test-adopt-to-seconds.sql` (42), `test-adopt-year.sql` (43), `test-adopt-unix-timestamp.sql` (39) | adopting `RANGE (TO_DAYS | TO_SECONDS | YEAR | UNIX_TIMESTAMP(col))`: part_config method, premake, exact integer bounds, rows per partition, retention drop and exchange, show_* and views with date-time bounds, dry run, pmax repair, manual create/drop, gap fill, dump, interval and layout refusals; the `UNIX_TIMESTAMP` file also covers `FLOOR(UNIX_TIMESTAMP())` and a `-03:00` table maintained from `+09:00` | done |
| `test-tz-dst-autumn.sql` (79) | `TIMESTAMP` tables in named zones across the autumn clock change (the repeated local hour): Europe/Berlin `1 hour`, `30 minute` and `1 day` on 2026-10-25, Australia/Sydney `1 hour` and Australia/Lord_Howe `1 day` on 2026-04-05; maintenance step by step over the change, exact partition lists and epoch bounds, no duplicate names, strictly increasing bounds, the repeated hour two real hours wide (25 hour day), premake still ahead, both instants of 02:30 in the same partition; every assertion is skipped when the time zone tables are not loaded | 0.9.0 |
| `test-adopt-epoch.sql` (42) | adopting integer-epoch `RANGE COLUMNS` layouts (milliseconds): the same checks in UTC, with the pmax alert at adoption | done |
| `test-adopt-ansi-quotes.sql` (11) | adopting `RANGE COLUMNS` (and, as a guard, `RANGE (TO_DAYS)`) tables created with `ANSI_QUOTES` in `sql_mode` (MySQL stores the partition expression with double quotes), from a session with and without `ANSI_QUOTES`, then maintenance | done |
| `test-no-pmax.sql` (63) | option `pmax false`: time, id, `TIMESTAMP`, epoch and adopted layouts grown with `ADD PARTITION`; the last partition survives retention and drop; gap fill, dump, check_default, the `has_pmax` guards and refusals | done |
| `test-tz-dst-edges.sql` (63) | time zone edges: `+05:30`, `+05:45` and `-09:30` tables (daily, hourly) at local midnight and one second before, the same maintenance from other session zones, session zone restored after a failing table, retention cut in the zone of the table, hourly epoch table in UTC; `Europe/Berlin` across the spring gap and the repeated hour (hourly and daily, 23 h and 25 h days, no partition for the skipped hour), skipped when the time zone tables are not loaded | 0.9.0 |
| `test-tz-dst-gap-fill.sql` (53) | `partition_gap_fill` and `show_partition_name` on a `TIMESTAMP` table in `Europe/Berlin` across the spring gap (2026-03-29, 02:00 to 02:59 local does not exist): a wide hand-made partition is split without a partition for the skipped hour (dry run statement, exact epoch bounds, no hole, second run does nothing), a partition spanning 01:00 to 03:00 local is left alone, names for values in and around the gap (existing and to be created, the gap ends and middle all in the partition after it) and in the repeated autumn hour, rows at 01:59:59 and 03:00:00 land on either side; skipped when the time zone tables are not loaded | 0.9.0 |
| `test-uuid7.sql` (47) | experimental UUIDv7 on `BINARY(16)`: bounds as the smallest UUID of the boundary, rows by embedded time, premake, retention, show_*, dry run, pmax repair, gap fill, dump, adoption, refusals | done |
| `test-uuid-variants.sql` (17) | uuid v1 swapped `BINARY(16)` and v7 text: bounds, rows by time, maintenance, refusals, dump, UTC clock | 0.7.0 |
| `test-dry-run-commands.sql` (24) | `_shell_quote`, `_gh_ost_cmd`, `_pt_osc_cmd`, `_spirit_cmd`: quoting of names and clauses with quotes, spaces, backslashes, backticks and newlines; no pt-osc line for a name with a comma; the error of a broken table is in its dry run | 0.7.0 |
| `shell/test-dry-run-commands.sh` (18) | the printed command lines parse back in a real shell to the original arguments | 0.7.0 |
| `test-create-partition-dry-run.sql` (16) | `create_partition` `dry_run`: no ALTER, no config row, `dry_run` log row, refusals kept, real call afterwards | 0.7.0 |
| `test-json-portability.sql` (9) | no `CAST(... AS JSON)`: dump booleans, a `_batch_range` batch through `partition_data_proc`, no routine definition contains `AS JSON` | 0.7.0 |
| `test-api-surface.sql` (55) | snapshot of the public API: routine names, parameter names and modes, view and table columns; internal `_` routines are not checked | 0.9.0 |
| `test-show-partitions.sql`, `test-check-default.sql` (16), `test-check-unique.sql`, `test-views.sql` | inspection objects and the views `partitions` and `status`; `check_default` skips a dropped table and a removed `pmax` | done |
| `test-create-partition-time.sql`, `test-create-partition-id.sql` | create partitions up to a value: names, bounds, limits, refusals | done |
| `test-config-cleanup.sql`, `test-run-analyze.sql` | stop managing; ANALYZE of one or all tables, logged, `lock_wait_timeout` 0 clamped to 1 and restored (run-analyze: 20 assertions) | done |
| `test-cov-interval-variants.sql` (39) | interval texts: every alias, case and padding, `03 day`, `2 hours`, `3 weeks`, stored normal form, rejected texts with exact messages (also 20-digit numbers), no config row after a refusal | 0.9.0 |
| `test-cov-option-helpers.sql` (33) | `_option_keys`, `_option_bool`, `_option_int`: defaults, accepted types, bounds, exact error messages | 0.9.0 |
| `test-cov-calendar-functions.sql` (28) | `_time_trunc`, `_time_steps`, `_time_add`: Monday weeks across New Year, quarters, month-end clamp, leap days, range overflow | 0.9.0 |
| `test-cov-bin-bound-hex.sql` (12) | `_bin_bound_hex`: NULL, `_binary 0x` and `X''` hex, the MariaDB quoted string with `\0`, `\n`, `\r`, `\\` and a doubled quote, short and MAXVALUE input; bounds read back (one with a two-byte utf8 character) from `information_schema` | 0.9.0 |
| `test-cov-grid-and-names.sql` (20) | `_time_floor` grid per unit, `_time_name` patterns, `_time_literal` | 0.9.0 |
| `test-cov-plain-helpers.sql` (43) | `_qi`, `_text_format`, `_epoch_factor`, `_part_place`, `_setting`, `_parse_interval`, `default_premake` clamp | 0.9.0 |
| `test-exec-retry-cap.sql` (8) | `_exec` with `lock_retries` 0 and `lock_retry_sleep` 4000000000 returns at once, a failed statement is deallocated, `lock_wait_timeout` 4000000000 still lets maintenance and `config_cleanup` run | 0.9.0 |
| `test-cov-exec-log.sql` (31) | `_exec` and `_log` called directly: ok, dry run and error rows, no retry for other errors, OUT values reset, p_msg NULL after success, run id, clock, `_fail(NULL)` | 0.9.0 |
| `test-scale-id-and-gap-fill.sql` (86) | volume on the id side and in `partition_gap_fill`: `create_partition_id` for 700 partitions (two statements), rows at the edges, maintenance after a high id, id retention dropping 500 partitions, `max_partitions_per_run` error and alert, id retention skipped with it; a 300-day and a 4-day partition split by `partition_gap_fill` (dry run, real run, no hole left, second run) | 0.9.0 |
| `test-custom-encoder-null-bound.sql` (8) | custom time encoder that returns `NULL` for a later bound: `run_maintenance_table` logs the error, `create_partition_time` and `partition_gap_fill` raise `time encoder returned NULL for a partition bound`, no partition is added or split, the rows stay | 0.9.0 |
| `test-gap-fill-text-uuid.sql` (69) | `partition_gap_fill` on a `text_format` table and on UUIDv7 tables (`BINARY(16)` and `CHAR(36)`): a four-day partition split into daily pieces, dry run statement, names, bounds in the column's format, contiguous bounds, rows per piece, second run changes nothing; the uuid assertions are reported as skipped on MariaDB | 0.9.0 |
| `test-upgrade.sql` + `shell/test-upgrade.sh` | install each released version, apply updates, compare schema with a fresh install | done |
| `test-decode-bounds.sql` (21) | `_decode_bounds`: one row per partition in `partman._partition_decoded` on a `DATETIME`, a `text_format` and an epoch table (row count, `pmax` with a NULL instant, ascending instants, first bound, agreement with the view `partitions`); `p_stats` 1 fills the statistics, 0 leaves them NULL; `_bounds(id, 0)` leaves the statistics NULL with the same positions, names and bounds as `_bounds(id, 1)` | 0.9.0 |
| `test-encode-decode.sql` (15) | `_encode_time` and `_decode_value` equal `_time_to_bound` and `_value_to_time` on a `DATETIME`, an epoch seconds and a `text_format` table, round trip, unknown id | 0.9.0 |
| `test-retention-odd-names.sql` (8) | retention drops and archives a partition whose name holds a backtick (possible on an adopted table) | 0.9.0 |
| `test-session-restore.sql` (17) | a statement that fails inside maintenance, a manual drop, gap fill or adoption leaves `lock_wait_timeout`, `group_concat_max_len` and the lock `partman.maintenance` as they were | 0.9.0 |
| `test-skip-reason.sql` (14) | `_skip_reason`: when scheduled maintenance must not run (read only, Group Replication secondary), with the inputs as parameters | 0.9.0 |
| `shell/test-build-definer.sh` (10) | `build.sh --definer` refuses an account that would break `sed` or the generated SQL, before it writes anything; needs no server | 0.9.0 |
| `shell/test-async-busy-retry.sh` (8) | async worker and a table busy with a manual run (another session holds `partman_data_<id>`): the job returns to `pending` with a message that says it will retry, `runs` is 1, `part_log` has the `ok` row 'waits: the table is busy', and after the lock is released the next run sets it `done` | 0.9.0 |
| `shell/test-manual-lock.sh` (39) | `drop_partition_*`, `partition_gap_fill`, `create_partition_*`, `undo_partition` and `config_cleanup` take `partman.maintenance`: while another session holds it they wait `lock_wait_timeout` and raise an error, changing nothing; a dry run takes no lock; the lock is released; `drop_partition_*`, `partition_gap_fill`, `create_partition_*` and `undo_partition` are also refused while another session holds `partman_data_<id>`, changing nothing and leaving `partman.maintenance` free | 0.9.0 |
| `test-cold-export-partition.sql` (106) | `export_partition` on `file:///` in `csv` and `text`, file and manifest checked, the S3 statement as text on a dry run, `overwrite`, refusals, a failed export written to `part_export` | 1.1.0 |
| `test-cold-export-pending.sql` (51) | `export_pending`: only archive tables without a `verified` manifest row, one table or all with `export_target`, a failed row replaced, one failure does not stop the next | 1.1.0 |
| `test-cold-record-export.sql` (48) | `record_export` (the call of `bin/export_parquet.sh`): equal counts `verified`, a difference `failed`, a row replaced, option checks | 1.1.0 |
| `test-cold-maintenance.sql` (54) | the cold step of `run_maintenance`: retention makes the archive table, the export follows, the warm drop waits for `export_warm_retention`; a failure is logged and the run goes on; dry run | 1.1.0 |
| `test-cold-drop-safety.sql` (43) | an archive table is never dropped without a `verified` row with equal counts older than the retention; a changed table or a bad `export_warm_retention` is an alert | 1.1.0 |
| `test-cold-option-overflow.sql` (7) | a target of 513 or more characters or a format of 9 or more is refused with a `partman:` message, not errno 1406 | 1.1.0 |
| `shell/test-cold-lock.sh` (31) | `export_partition`, `export_pending` and `record_export` take `partman.maintenance`: another holder makes them wait and raise, a dry run takes no lock | 1.1.0 |
| `shell/test-cold-update.sh` (44) | update 1.0.0 to 1.1.0 from the dist file of the tag `v1.0.0`: the new dist refuses the 1.0.0 layout and names the update, the update adds the three columns, `part_export` and the comment, a second run is refused, the 1.0.0 routines still run | 1.1.0 |
| `shell/test-export-parquet-script.sh` (30) | `bin/export_parquet.sh` against stub `duckdb` and `mysql` clients: arguments, `--dry-run`, refusal of `--password`, exit codes, the `record_export` call; needs no server | 1.1.0 |
| `test-cold-restore-refusals.sql` (33) | `restore_partition` refusals and dry run: no verified row, a failed row, Parquet and other formats, the partition still live (`allow_live`), an existing table (`replace`), option errors, `verify` without a table, the dry run for a `file:///` and an S3 target; a refused call creates nothing, logs no `restore` row and frees the lock | 1.1.0 |
| `shell/test-cold-restore-roundtrip.sh` (42) | `export_partition` on `file:///` in `csv` and `text`, drop of the archive table, `restore_partition` (MariaDB in one call, MySQL in two with the client running the `LOAD DATA`): count and MD5 equal for `DATETIME(6)`, `DECIMAL`, NULL and utf8mb4 text with quotes, commas, backslashes, line breaks and tabs; `replace`, a count mismatch drops the table, the lock | 1.1.0 |
| `shell/test-export-parquet-real.sh` (14) | `bin/export_parquet.sh` against a real DuckDB 2.0.0 (mysql extension) and a real server: 1000 rows of mixed types to a Parquet file, read back with DuckDB, `record_export` leaves a `verified` row with the right count; skipped when DuckDB or a server is missing | 1.1.0 |
| `test-conv-verify-before-swap.sql` (8) | `convert_verify`: row count and checksum of the plain table against the partitioned copy before the swap | 1.1.0 |
| `test-conv-happy-path.sql` (32) | whole conversion of a plain table of 20000 rows: copy up to D-1, tail, swap, counts, partitions | 1.1.0 |
| `test-conv-rerun-after-done.sql` (8) | `partition_data_proc` over a finished copy: no duplicate key error, only new rows copied, no stuck marker | 1.1.0 |
| `test-conv-tail-idempotent.sql` (17) | the tail copy of the rows written after the last batch can run again with no duplicates | 1.1.0 |
| `test-conv-resume-batches.sql` (27) | the copy stopped by `batches` or by an error and resumed to the same result | 1.1.0 |
| `test-conv-rollback.sql` (24) | the manual rollback after the swap (`RENAME TABLE` back) and what it keeps | 1.1.0 |
| `test-conv-autoincrement.sql` (12) | the `AUTO_INCREMENT` counter across the swap | 1.1.0 |
| `test-conv-autoincrement-old-counter.sql` (3) | ids the old table already handed out stay below the counter of the new one | 1.1.0 |
| `test-conv-grants-views-triggers.sql` (22) | what the swap does to grants, views and triggers around the table | 1.1.0 |
| `test-conv-pk-without-partition-column.sql` (18) | the new table's keys must include the partition column; the refusal and the fix | 1.1.0 |
| `test-conv-cutover-happy.sql` (25) | `convert_cutover` in one call: swap, tail, verification, `part_config` row renamed, `part_log` steps | 1.1.0 |
| `test-conv-cutover-dry-run.sql` (16) | `convert_cutover` with `dry_run`: plan and statements returned, nothing changes, no lock taken | 1.1.0 |
| `test-conv-cutover-refusals.sql` (17) | refusals before any change: foreign key, different columns, no primary key, an existing old table, `already converted` | 1.1.0 |
| `test-conv-cutover-rollback.sql` (23) | `convert_cutover` with `rollback` and `copy_back`, rows written meanwhile copied to the plain table | 1.1.0 |
| `test-conv-cutover-verify-strict.sql` (22) | `pre_verify` and the strict verification after the swap: a copy that differs stops the call and says where the names are | 1.1.0 |
| `test-conv-cutover-mariadb-no-lock-tables.sql` (4) | the single `RENAME TABLE` swap that the `LOCK TABLES` recipe cannot do on MariaDB (error 1192) | 1.1.0 |
| `shell/test-conv-concurrent-writes.sh` (25) | a conversion with an application writing the whole time: no row lost | 1.1.0 |
| `shell/test-conv-cutover-concurrent-writes.sh` (11) | `convert_cutover` while another session inserts one row per statement: every row is in the new table | 1.1.0 |
| `shell/test-conv-cutover-lock-wait.sh` (15) | `convert_cutover` with a transaction left open on the table: the `RENAME` waits, then stops with both names and all data as they were | 1.1.0 |
| `shell/test-conv-rename-atomic.sh` (19) | the swap `RENAME` seen from other sessions: no moment without the table name | 1.1.0 |
| `shell/test-conv-resume-kill.sh` (15) | the copy killed in the middle (`KILL` of the connection) resumes to the same result | 1.1.0 |
| `test-dflt-drain-dry-run.sql` (9) | `dry_run` of `partition_data_proc` on a pmax drain: plan, no change, no marker | 1.1.0 |
| `test-dflt-drain-intervals.sql` (25) | pmax drain for a month and a day interval across month, year and short-month boundaries | 1.1.0 |
| `test-dflt-drain-small-batch.sql` (31) | a `batch_size` far below the rows per partition, by both methods | 1.1.0 |
| `test-dflt-maintenance-pmax-rows.sql` (26) | `run_maintenance` when pmax already holds rows of the range the new partitions will cover | 1.1.0 |
| `test-dflt-misnamed-partition-report.sql` (5) | `run_maintenance` logs one alert naming a partition whose name does not match its bound; nothing else changes | 1.1.0 |
| `test-dflt-resume-interrupted.sql` (27) | a pmax drain that stops half way (`batches`, or a position left by a dead session) resumes where it left off | 1.1.0 |
| `test-dflt-wrong-bounds.sql` (23) | partitions changed by hand with `REORGANIZE`: a wide partition is split back, a hole is filled | 1.1.0 |
| `shell/test-dflt-reorganize-concurrent.sh` (10) | the `reorganize` drain of pmax while another session keeps inserting | 1.1.0 |
| `test-idx-exchange.sql` (23) | `EXCHANGE PARTITION` needs identical structure and indexes (error 1736); retention and archive on that | 1.1.0 |
| `test-idx-foreign-key.sql` (13) | foreign keys and partitioning exclude each other (error 1506, both directions) | 1.1.0 |
| `test-idx-local-index.sql` (13) | indexes are local to a partition: `ADD INDEX` on the parent reaches every partition and new ones | 1.1.0 |
| `test-idx-maintenance.sql` (18) | `ANALYZE`, `CHECK`, `REBUILD` and `OPTIMIZE PARTITION` by hand leave layout and `part_config` as they were | 1.1.0 |
| `test-idx-null-pmax.sql` (13) | NULL in the control column lands in the lowest partition, a server behavior that pmax checks must account for | 1.1.0 |
| `test-idx-partition-limit.sql` (16) | the 8192 partition limit (error 1499, subpartitions included) | 1.1.0 |
| `test-idx-timezone.sql` (13) | bounds do not depend on the session `time_zone` of the caller of `run_maintenance` | 1.1.0 |
| `test-idx-unique-key.sql` (17) | a PK or UNIQUE key without the partition column (error 1503) and the message the product adds | 1.1.0 |
| `shell/test-idx-pruning.sh` (48) | partition pruning: how many partitions `EXPLAIN` says a query touches, for the predicates DBAs use | 1.1.0 |
| `shell/test-idx-show-create.sh` (8) | `SHOW CREATE TABLE` of a managed table lists an added index once, before the partition clause | 1.1.0 |
| `test-mnt-dry-run.sql` (28) | every procedure that changes partitions and has a dry run: plan logged, nothing changed | 1.1.0 |
| `test-mnt-partition-data-proc-dry-run.sql` (6) | `dry_run` of `partition_data_proc` for a pmax drain and for a source table | 1.1.0 |
| `test-mnt-undo-proc-dry-run.sql` (6) | `dry_run` of `undo_partition_proc`: plan returned, no row moves, no marker | 1.1.0 |
| `test-mnt-isolation.sql` (24) | a managed table that was renamed, dropped, un-partitioned or lost its pmax outside partman does not stop the others | 1.1.0 |
| `test-mnt-premake-gap.sql` (26) | premake fills contiguously from the last existing partition: a table already ahead gets none, a gap is closed | 1.1.0 |
| `test-mnt-retention-archive.sql` (30) | retention archive paths: `keep_table` 0 and 1, `retention_schema`, a name over 64 characters, an archive table left by an earlier run | 1.1.0 |
| `test-mnt-retention-catalog.sql` (13) | retention reads its limits from the real bounds in the catalog, never from the partition name | 1.1.0 |
| `test-mnt-retention-unit.sql` (27) | a wrong or odd retention value never drops recent data | 1.1.0 |
| `test-mnt-scheduler-off-alert.sql` (1) | the view `status` has the column `event_scheduler` | 1.1.0 |
| `test-mnt-datetime-time-zone.sql` (30) | option `time_zone` on `DATETIME` and `DATE` tables: same layout from a UTC and a +10:00 session, initial partitions in the option's zone, NULL still follows the session (the documented default), invalid zone and `TIMESTAMP` refused with nothing created, `part_log` and `maintenance_last_run` in the caller's zone, dump | 1.1.0 |
| `test-mnt-timezone.sql` (21) | the session time zone of whoever runs maintenance does not change the partitions of a `TIMESTAMP` table | 1.1.0 |
| `test-mnt-visibility.sql` (30) | what a DBA sees without reading the catalog: views `partitions` and `status`, `show_*`, with the caller's privileges | 1.1.0 |
| `test-mnt-status-stats.sql` (7) | `partman.status` on a time table with 317 partitions and an id table: partitions, premade, rows in pmax, oldest, newest and partitions left; premade of the id table follows the last partition that holds rows; one read of the view opens no table per partition (MySQL `Table_open_cache_hits`; skipped on MariaDB, which has no per partition statistics) | done |
| `shell/test-mnt-lock-isolation.sh` (13) | a table that cannot be altered because another session holds a metadata lock is skipped and the others are maintained | 1.1.0 |
| `shell/test-mnt-single-flight.sh` (15) | maintenance runs one at a time: a second call during a long run logs `skip` and returns | 1.1.0 |
| `shell/test-crash-maintenance.sh` (29) | `kill -9` of the server during `run_maintenance` (premake `REORGANIZE` of an 80000 row `pmax`, retention `EXCHANGE`, once while a partition `ALTER` runs, held in the process list by an open reader, and once while the `EXCHANGE` waits on a lock): no row lost or twice (count and `CRC32` over table and archives), the next run converges, a second changes nothing | 1.1.0 |
| `shell/test-crash-resume.sh` (28) | `kill -9` during `partition_data_proc` (copy of a plain table, drain of `pmax`): whole batches only, marker and position kept, the same call resumes to the exact count and checksum | 1.1.0 |
| `shell/test-crash-cutover.sh` (36) | `kill -9` during `convert_cutover`: while the `RENAME` waits (all or nothing, the same call then succeeds) and after the `RENAME` during the tail (swap whole, `rollback` then the forward call end with every row) | 1.1.0 |
| `shell/test-crash-export.sh` (21) | `kill -9` during `export_partition` to `file:///` (server held to a tenth of a core so the file is half written): manifest never `verified`, refusal without `overwrite`, `failed` over the partial file, `verified` after the file is removed, same SHA-256 as a plain `INTO OUTFILE` | 1.1.0 |
| `shell/test-crash-restore.sh` (15) | `kill -9` of MariaDB during the `LOAD DATA` of `restore_partition`: table absent or empty, no `ok` row, a call with `replace` restores every row; skipped on MySQL (the load is the client's, errno 1295) | 1.1.0 |
| `test-fix-create-batches.sql` (5) | `create_partition_id` adds partitions in statements of 400; a later failure keeps the earlier ones and says how many | Unreleased |
| `test-fix-create-checks.sql` (12) | `create_partition` refuses a table that is not InnoDB and a key without the control or subpartitioning column, also in a dry run | Unreleased |
| `test-fix-create-timestamp-range.sql` (7) | a `TIMESTAMP` bound past the range of `UNIX_TIMESTAMP` is refused, not left out | Unreleased |
| `test-fix-cutover-columns.sql` (9) | `convert_cutover` copies by column name: generated and `INVISIBLE` columns | Unreleased |
| `test-fix-cutover-composite-tail.sql` (5) | the tail carries a low key written after the copy when the first key column does not increase | Unreleased |
| `test-fix-cutover-deleted-after-copy.sql` (25) | a row deleted from the old table after its copy stops the cutover, or is reported after the swap | Unreleased |
| `test-fix-cutover-config.sql` (27) | `part_config` follows the live table when a check after the `RENAME` fails, forward and rollback; a call after an unfinished one says so, also with `old_name` or without the old table | Unreleased |
| `test-fix-data-dryrun-stats.sql` (3) | `dry_run` estimates rows from current statistics | Unreleased |
| `test-fix-data-dump-key-quotes.sql` (4) | dump of a `KEY` subpartitioned table created under `ANSI_QUOTES` | Unreleased |
| `test-fix-data-interval-integer.sql` (14) | `batch_interval` refuses a source control column of the wrong type, and a value past `BIGINT` | Unreleased |
| `test-fix-data-rerun-stop.sql` (12) | a rerun over a finished copy that stops early keeps skipping existing keys | Unreleased |
| `test-fix-data-stage-recovery.sql` (15) | a stage drain that fails at either end can be run again | Unreleased |
| `test-fix-definer-reserved-schema.sql` (14) | tables of the system schemas and of `partman` are refused | Unreleased |
| `test-fix-export-invisible.sql` (14) | a table with `INVISIBLE` columns is not exported, replaced or warm dropped | Unreleased |
| `test-fix-export-pending.sql` (10) | a live-partition export does not stand for the archive table | Unreleased |
| `test-fix-maintain-check-default-undo.sql` (3) | `check_default` skips an unpartitioned table kept in `part_config` | Unreleased |
| `test-fix-maintain-list-analyze.sql` (2) | `LIST COLUMNS`: analyze targets the previous partition | Unreleased |
| `test-fix-maintain-pmax-text.sql` (8) | a text value that does not parse does not stop premake | Unreleased |
| `test-fix-maintain-raise-on-error.sql` (9) | setting `raise_on_error` | Unreleased |
| `test-fix-maintain-status.sql` (5) | `status.premade` uses the `time_zone` of the table and counts `pmax` rows | Unreleased |
| `test-fix-retention-manual.sql` (20) | manual drops: bad-row guard, `sql_require_primary_key`, first error, `INSTANT`, `AUTO_INCREMENT` index | Unreleased |
| `test-fix-undo-resume.sql` (17) | `undo_partition_proc` resumes on a table that is already unpartitioned | Unreleased |
| `test-fix-undo-subpart-estimate.sql` (3) | the dry run of undo counts every subpartition | Unreleased |
| `shell/test-fix-create-codec-invoker.sh` (13) | a `SQL SECURITY INVOKER` encoder is refused | Unreleased |
| `shell/test-fix-create-long-trx.sh` (10) | `create_partition_id` and `partition_gap_fill` do not queue an `ALTER` behind a long transaction | Unreleased |
| `shell/test-fix-create-sql-mode.sh` (8) | installed with an empty `sql_mode`, invalid options and values are still refused | Unreleased |
| `shell/test-fix-cutover-binary-key.sh` (10) | `convert_cutover` with a `BINARY(16)` primary key | Unreleased |
| `shell/test-fix-cutover-counter.sh` (9) | inserts into the old table after the counter was raised: retry and `id collision` | Unreleased |
| `shell/test-fix-cutover-tail-delete.sh` (10) | a row deleted after the swap is not inserted again | Unreleased |
| `shell/test-fix-data-lost-update.sh` (9) | a copy with delete locks its batch, so an `UPDATE` under `READ COMMITTED` is not lost | Unreleased |
| `shell/test-fix-definer-placeholder.sh` (10) | `bin/create_definer.sql` stops on the placeholder password | Unreleased |
| `shell/test-fix-export-lockwait.sh` (2) | `export_pending` caps `schema_lock_wait` at 3600 seconds | Unreleased |
| `shell/test-fix-export-restore.sh` (37) | `restore_partition` safety: pending and restored tables, `_mpmold`, names of 64 characters, a partition archived again after its export | Unreleased |
| `shell/test-fix-maintain-analyze-read-only.sh` (7) | `run_analyze` does nothing on a read-only server | Unreleased |
| `shell/test-fix-maintain-long-trx-tz.sh` (7) | the age of a blocking transaction does not depend on the session time zone | Unreleased |
| `shell/test-fix-retention-sessions.sh` (16) | manual drops and retention with more than one session | Unreleased |
| `shell/test-fix-shell-build.sh` (6) | release bundle holds `LICENSE` and `NOTICE`; `build.sh` refuses an unlisted table file | Unreleased |
| `shell/test-fix-shell-cold-fixture.sh` (2) | the cold tier upgrade test runs on a checkout without tags | Unreleased |
| `shell/test-fix-shell-parquet.sh` (9) | `bin/export_parquet.sh`: file name, password quoting and redaction | Unreleased |
| `shell/test-fix-shell-throttle.sh` (15) | `bin/throttle_on_replica_lag.sh`: options, time limit, MariaDB channels | Unreleased |
| `shell/test-fix-shell-upgrade.sh` (12) | `bin/upgrade.sh`: dist choice, `$MYSQL`, rerun after a failure | Unreleased |
| `shell/test-fix-completion-type.sh` (14) | `partition_data_proc`, `convert_cutover` and `undo_partition_proc` with `completion_type` `CHAIN` and `RELEASE` | Unreleased |
| `shell/test-fix-undo-late-rows.sh` (11) | a row that arrives during `undo_partition_proc` survives | Unreleased |

The `test-crash-*.sh` files start a server of their own (container `<suite container>-crash-<name>`, own volume, 700 MB), kill it with `docker kill -s KILL`, start it again on the same volume and run the same call; the helpers are in `tests/shell/crash-lib.sh`, which is not a test. Each removes its container and volume on exit. They take a few minutes each.

`tests/pending/` holds tests of behavior that is documented but that a DBA may expect to differ; `tests/run.sh` does not run them. At 1.1.0 it has no file: the lacuna it held (a `DATETIME` table has no stored zone, so `run_maintenance` uses `NOW()` of the calling session) is closed by the option `time_zone` and covered by `test-mnt-datetime-time-zone.sql`; the default without the option stays session dependent, documented in [faq.md](faq.md) and asserted by that test.

Every new feature lands with its test file in the same change, and a bug fix
lands with a test that fails without it.
