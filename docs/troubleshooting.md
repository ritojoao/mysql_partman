# Troubleshooting

An operator runbook. Each entry has a symptom, a check (SQL you can paste) and a fix. The facts come from the
pages linked in each entry; the full list of `part_log` messages and errors is in
[log_and_errors.md](log_and_errors.md). Examples use the table `app.events`.

- [Maintenance did not run](#maintenance-did-not-run)
- [Rows are piling up in pmax](#rows-are-piling-up-in-pmax)
- [An ALTER waits on a metadata lock or hits lock_wait_timeout](#an-alter-waits-on-a-metadata-lock-or-hits-lock_wait_timeout)
- [Retention did not drop anything](#retention-did-not-drop-anything)
- [A partition is missing (gap)](#a-partition-is-missing-gap)
- [A run stopped early on load limits](#a-run-stopped-early-on-load-limits)
- [Error rows in part_log](#error-rows-in-part_log)
- [Server crash during an operation](#server-crash-during-an-operation)
- [An upgrade left a version mismatch](#an-upgrade-left-a-version-mismatch)
- [A replica differs from the source](#a-replica-differs-from-the-source)

## Maintenance did not run

**Symptom.** No new partitions. `partman.status.seconds_since_last_run` keeps growing, or `maintenance_last_run`
is `NULL`. Rows start to land in `pmax`.

**Check.** Four causes, in this order.

```sql
-- 1. Is the event scheduler on?
SELECT @@event_scheduler;

-- 2. Is the event there and enabled? STATUS must be ENABLED. On a replica it shows SLAVESIDE_DISABLED
--    (REPLICA_SIDE_DISABLED since 8.2); that is expected there.
SELECT EVENT_NAME, STATUS, LAST_EXECUTED FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman';

-- 3. Is the server read only? Any of the three being 1 makes a run skip.
SELECT @@GLOBAL.read_only, @@GLOBAL.super_read_only, @@GLOBAL.innodb_read_only;

-- 4. Is this a Group Replication member that is not PRIMARY? (No row: not a member.)
SELECT MEMBER_ROLE FROM performance_schema.replication_group_members WHERE MEMBER_ID = @@GLOBAL.server_uuid;
```

Then read what the runs wrote. A skipped run logs one row without a table:

```sql
SELECT logged_at, status, message FROM partman.part_log
 WHERE action = 'maintenance' AND status IN ('skip', 'skipped') ORDER BY id DESC LIMIT 20;
```

`skipped` with `server is read only (setting skip_read_only is on); nothing done` or `Group Replication member is
not PRIMARY ...` is cases 3 and 4. `skip` with `another maintenance run holds the lock` is a second run that
overlapped the first; nothing is lost. `skipped` with `table skipped: session <id> holds a metadata lock ...` is one
table waiting for a long transaction (see [An ALTER waits on a metadata lock](#an-alter-waits-on-a-metadata-lock-or-hits-lock_wait_timeout)).
Also check that the per-table flag is on:

```sql
SELECT table_name, automatic_maintenance, maintenance_last_run FROM partman.part_config;
```

**Fix.**

- Scheduler off: set `event_scheduler = ON`. On RDS and Aurora it is set in the parameter group.
- Event disabled: `ALTER EVENT partman.run_maintenance_event ENABLE;`. Also enable it on a replica that was just
  promoted.
- Read only or non-primary: this is by design. Run maintenance on the writable primary. Leave the setting
  `skip_read_only` as `on` on replicas.
- `automatic_maintenance = 0`: set it back to 1. `run_maintenance_table` ignores the flag, so a manual call works
  meanwhile.
- Catch up once: `CALL partman.run_maintenance();`.

See [cookbook.md](cookbook.md) (recipes 4, 5 and 8), [replication.md](replication.md#run-maintenance-on-the-primary-only)
and [monitoring.md](monitoring.md#what-can-go-wrong).

## Rows are piling up in pmax

**Symptom.** `partman.status.pmax_rows_estimate` is above 0, `premade` is below `premake`, or `part_log` has
`check_pmax` or `premake` alerts.

**Check.**

```sql
CALL partman.check_default(1);     -- exact count per table; empty result = clean
SELECT table_schema, table_name, premade, premake, pmax_rows_estimate FROM partman.status WHERE pmax_rows_estimate > 0;
SELECT logged_at, action, message FROM partman.part_log
 WHERE status = 'alert' AND action IN ('check_pmax', 'premake') ORDER BY id DESC LIMIT 20;
```

The causes are maintenance that did not run (previous entry), a `premake` too small for the insert rate, or a
row with a date far in the future.

**Fix.**

- Up to `pmax_repair_max_rows` rows (default 100000): the next run creates the partitions the rows belong to.
  `CALL partman.run_maintenance_table('app.events', NULL, 0);` does it now.
- More rows: `CALL partman.partition_data_proc('app.events', NULL, '{"batch_size": 10000, "sleep": 1}');` drains
  `pmax` in slices. Each slice is a `REORGANIZE` that blocks writes to its rows, so use a quiet time. Stop with
  `"batches": N` and call again to resume. Details, all pinned by tests:
  - `batch_size` may be far below the rows of one partition (7 against 40 rows a day): a day is then drained in several
    slices, nothing is lost or duplicated, and a second call on the drained table does nothing and raises no key error
    (`test-dflt-drain-small-batch.sql`).
  - Two methods drain: the default `reorganize`, and `"method": "stage"`, which moves the rows through a staging table
    named `<table>_pmax_stage`. Both give the same result (`test-dflt-drain-small-batch.sql`).
  - A stopped drain (`batches`, a failure, or a session that died) leaves `partition_data_in_progress = 1` and the
    position in `partition_data_position`. Call again with the same options to resume; rows that reached `pmax`
    meanwhile are drained too, and the resume is logged. A drain with the other method is refused until the run ends.
    The stage table is kept for the resume (`test-dflt-resume-interrupted.sql`).
- Alert `more than max_partitions_per_run (<n>) partitions needed; nothing created`: look at
  `MAX(<control column>)` and at the rows in `pmax`. Fix or delete a bad row (a typo date, a huge id), or raise
  `max_partitions_per_run` if the jump is real.
- Alert `would exceed 8192 partitions`: lengthen the interval or set a `retention`. See
  [cookbook.md](cookbook.md#6-approaching-8192-partitions).
- Raise `premake` if the insert rate needs it.

See [cookbook.md](cookbook.md#7-rows-landing-in-pmax) and [faq.md](faq.md#rows-are-in-pmax-what-happens-and-what-do-i-do).

## Maintenance created nothing after a long stop

**Symptom.** The scheduler or the whole server was down for a long time, maintenance runs again and still no partition
appears. `partman.status.alerts_24h` grows by one per run, `premade` stays low, and `part_log` has `premake` alerts.

**Cause.** `premake` fills contiguously from the last existing partition up to now plus `premake`. When that needs more
partitions than `max_partitions_per_run` (default 100), the run logs the alert `more than max_partitions_per_run (<n>)
partitions needed; nothing created` and creates nothing. It is an alert, not an error, and a second run is refused the
same way: there is no partial progress (`tests/test-mnt-premake-gap.sql`, `tests/test-idx-partition-limit.sql`).

**Fix.** Raise the limit once, run maintenance, then put it back if you want the guard:

```sql
UPDATE partman.part_config SET max_partitions_per_run = 400 WHERE table_schema = 'app' AND table_name = 'events';
CALL partman.run_maintenance_table('app.events', NULL, 0);
```

One call creates every missing partition up to now plus `premake`, with no hole (a scheduler down for 11 months on a daily
table: 339 partitions plus `pmax`). Check the total against the 8192 limit first
(see [cookbook.md](cookbook.md#6-approaching-8192-partitions)). If the alert shows after a normal run instead, a row with a far
future date is the likely cause (see [Rows are piling up in pmax](#rows-are-piling-up-in-pmax)).

## A partition name does not match its bound

**Symptom.** A partition such as `p20261299`, or one named after the last of three merged days, sits in a table made with
`REORGANIZE PARTITION` by hand. Nothing complains.

**Cause.** The product trusts the bound, never the name. `partition_gap_fill` plans nothing when the bounds are contiguous,
`check_default` only reads `pmax`, and `run_maintenance` neither fails nor creates a duplicate; rows stay where they are and
maintenance keeps adding partitions after the odd one (`tests/test-dflt-wrong-bounds.sql`). No `part_log` row reports the
odd name. This is not verified by the suite as an alert: a test that expects one is still pending
(`tests/pending/test-dflt-misnamed-partition-report.sql`).

**Fix.** Find it by comparing names with bounds, and rename it with a `REORGANIZE PARTITION` into one named for its bound.
Do it before relying on retention or a drop by name:

```sql
CALL partman.show_partitions('app.events', 'ASC');    -- bounds, rows and sizes per partition
```

A partition wider than the interval is a different case: `partition_gap_fill` splits it back, every row kept in its day
(dry run first, a second run is a no-op); see [A partition is missing (gap)](#a-partition-is-missing-gap).

## An ALTER waits on a metadata lock or hits lock_wait_timeout

**Symptom.** Statements on the table queue up, a partition `ALTER` does not finish, or `part_log` has `retry` and
`error` rows with error 1205 (`attempt <n>, errno 1205: ...`) or 1213 (deadlock).

**Check.** Partition DDL needs an exclusive metadata lock, and it waits behind every open transaction that has
touched the table.

```sql
SELECT * FROM performance_schema.metadata_locks WHERE OBJECT_SCHEMA = 'app' AND OBJECT_NAME = 'events';
SELECT * FROM sys.schema_table_lock_waits;      -- the waiting and the blocking session

SELECT logged_at, action, status, message FROM partman.part_log
 WHERE status IN ('retry', 'skipped', 'error') ORDER BY id DESC LIMIT 30;
```

**Fix.**

- End the blocking transaction, or kill that session (`sql_kill_blocking_connection` in the view above).
- Maintenance already skips a table while a transaction older than `long_trx_threshold` (default 60 s) holds a
  metadata lock on it, and logs a `skipped` row naming the session. The table is maintained on a later run.
- A `retry` followed by `ok` was a lock wait that passed. Many of them: raise `lock_retries` or
  `lock_wait_timeout` on the table (`UPDATE partman.part_config SET ...`). A shorter `lock_wait_timeout` makes
  the `ALTER` give up and retry instead of queueing other statements behind it.
- A replica can be the blocker: the replicated `ALTER` uses the replica's own `lock_wait_timeout`, not the one in
  `part_config`. See [replication.md](replication.md#a-replica-that-blocks-the-applier).
- If a `gh-ost`, `pt-online-schema-change` or `spirit` run is changing the table, pause maintenance for it first
  (`automatic_maintenance = 0`), see [concurrency.md](concurrency.md#online-schema-change-tools).

See [concurrency.md](concurrency.md#metadata-locks).

## Retention did not drop anything

**Symptom.** The table grows and old partitions stay.

**Check.**

```sql
SELECT table_name, retention, retention_keep_table, retention_schema, automatic_maintenance, maintenance_last_run
  FROM partman.part_config WHERE table_schema = 'app' AND table_name = 'events';

-- what a run would do now, without doing it
CALL partman.run_maintenance_table('app.events', NULL, 1);

SELECT logged_at, status, message FROM partman.part_log
 WHERE table_schema = 'app' AND table_name = 'events' AND action = 'retention' ORDER BY id DESC LIMIT 20;
```

Causes, from the documented messages:

- `retention` is not set, or `automatic_maintenance` is 0, or the whole run did not happen (see
  [Maintenance did not run](#maintenance-did-not-run)).
- Only partitions whose upper bound is at or below `NOW() - retention` (time) or `MAX(control) - retention` (id)
  go. The last partition before `pmax` is never removed, and an empty id table expires nothing.
- `error`: `archive table <table> already exists and holds rows; partition <name> not archived`.
- `error`: `archive table <table> waits for a restore; partition <name> not archived`.
- `error`: `partition <name> not dropped: rows written after EXCHANGE (or unreadable); move them into <archive>`.
- A manual `drop_partition_time`, `drop_partition_id` or `drop_partition` call raises `retention failed: ...`:
  `MAX(<column>) is over max_partitions_per_run partitions ahead; check for bad rows` (id table with a bad row),
  `session <n> holds a metadata lock on the table in a long transaction`, `INSTANT columns block EXCHANGE`, or the
  first `error` of the call.
- `error`: `retention_keep_table = 1 cannot work with subpartitions (EXCHANGE is refused); set it to 0`.
- `alert`: `retention_keep_table = 1 needs EXCHANGE PARTITION, which MySQL refuses on a table with columns added
  or dropped with ALGORITHM=INSTANT ...`.
- `alert`: `skipped: MAX(<column>) = <value> is more than max_partitions_per_run (<n>) partitions ahead ...` on an
  id table with a bad row.
- `error` from `_exec` with errno 1205: a lock wait that outlasted the retries (see the previous entry). In archive
  mode the later partitions are left for the next run.

**Fix.** Match the message: rename a non-empty archive table that holds rows;
finish a pending restore with `verify`, or drop that table; stop writes to expired ranges and move the late rows into
the archive table; end the long transaction; set `retention_keep_table = 0` on a
subpartitioned table; rebuild the table (`ALTER TABLE ... ENGINE=InnoDB`) or set `retention_keep_table = 0` for the
instant-columns alert; fix or delete the bad row for the id-table alert. Retention runs again on the next run.

See [faq.md](faq.md#retention) and [log_and_errors.md](log_and_errors.md#alerts-and-what-to-do).

## A partition is missing (gap)

**Symptom.** A partition name you expect is not in the table, for example a day between two others, because one
existing partition spans several intervals (after a manual merge, a changed interval or a repaired `pmax`).

**Check.**

```sql
CALL partman.show_partitions('app.events', 'ASC');    -- bounds, rows and sizes per partition
CALL partman.partition_gap_fill('app.events', 1);     -- dry run: the splits it would make
```

**Fix.** `CALL partman.partition_gap_fill('app.events', 0);` splits partitions wider than the interval with
`REORGANIZE PARTITION`. It copies the rows of every partition it splits and blocks writes to it, so run the dry
run first and a real run in a quiet period. A partition is left as it is, with an `alert` in `part_log`
(action `gap_fill`), when:

- it needs more pieces than `max_partitions_per_run`;
- the pieces would take the table past 8192 partitions;
- it holds more than `pmax_repair_max_rows` rows;
- a piece would take the name of another partition;
- a transaction older than `long_trx_threshold` seconds holds a metadata lock on the table (real runs).

Fix the cause named in the message (see [log_and_errors.md](log_and_errors.md#alerts-and-what-to-do)) and run it
again. Do not run `partition_gap_fill` on a partition you merged on purpose to stay under 8192: it would split it
again. See [faq.md](faq.md#how-do-i-split-a-partition-that-spans-several-intervals).

## A run stopped early on load limits

**Symptom.** `partition_data_proc` or `undo_partition_proc` returns before it is done and the data is not fully
moved. This only happens when the call used `max_threads_running`, `max_history_length` or `max_applier_queue`
(0.9.0).

**Check.**

```sql
SELECT logged_at, action, status, message FROM partman.part_log
 WHERE action IN ('partition_data', 'undo') AND message LIKE 'paused:%' ORDER BY id DESC LIMIT 10;
```

The message reads, for example, `paused: Threads_running 12 > 5 for 60 s, run stopped`. The same procedures also
stop on purpose with `stopped after <n> batches (option batches); run again to resume`.

**Fix.** The position is kept. Call the same procedure again with the same options and it resumes. If it keeps
stopping, run it when the server is quieter, raise the limit, or raise `max_wait` (seconds, 0 to 86400, default
60: the longest one pause may last). `max_wait` needs no limit option: alone it bounds the pause on the throttle flag. For asynchronous
replica lag use that flag (`throttle_set`, `bin/throttle_on_replica_lag.sh`): a source cannot read the lag in SQL. While
a copy is unfinished, maintenance skips the table with `table skipped: partition_data_proc has not finished; run it
again to completion` (or `undo_partition_proc`).

See [mysql_partman.md](mysql_partman.md#data-movement) and [log_and_errors.md](log_and_errors.md#part_log-actions-and-statuses).

## Error rows in part_log

**Symptom.** `partman.status.last_status = 'error'`, `errors_24h > 0`, or `maintenance_last_run` is `NULL` for a
table.

**Check.**

```sql
SELECT logged_at, table_schema, table_name, action, status, statement, message
  FROM partman.part_log WHERE status IN ('error', 'alert') ORDER BY id DESC LIMIT 50;

SELECT table_schema, table_name, last_status, errors_24h, alerts_24h, seconds_since_last_run
  FROM partman.status WHERE last_status IN ('error', 'alert') OR errors_24h > 0;

-- everything the last run did
SELECT * FROM partman.part_log WHERE run_id = (SELECT MAX(run_id) FROM partman.part_log) ORDER BY id;
```

A table that fails does not stop the run: the error is logged as a `maintenance` row (`errno <n>: <message>`),
`maintenance_last_run` of that table becomes `NULL` and the next table runs. The `statement` column holds the DDL
that failed. The usual causes are a lock wait that outlasted the retries (error 1205), an archive table that
already holds rows, `EXCHANGE` refused by MySQL, and an unexpected layout (the last partition is not `pmax`, or a
table with `has_pmax = 0` has a `MAXVALUE` partition).

**Fix.** Look up the message in [log_and_errors.md](log_and_errors.md#part_log-actions-and-statuses) and fix its
cause. Then run `CALL partman.run_maintenance_table('app.events', NULL, 0);` for the table. A successful run sets
`maintenance_last_run` again. Rows older than `log_retention_days` (90 by default) are purged by `run_maintenance()`, `run_maintenance_proc()` and `run_maintenance_schema()` (and the events that call them), not in a dry run and not for `run_maintenance_table` of one table (with `p_table` NULL it purges like `run_maintenance()`).

See [cookbook.md](cookbook.md#9-read-part_log-for-failures) and [monitoring.md](monitoring.md#queries).

## Server crash during an operation

**Symptom.** The server was killed (power loss, OOM killer, `kill -9`) while `run_maintenance`,
`partition_data_proc`, `convert_cutover`, `export_partition` or `restore_partition` was running. Nothing in
`part_log` says what happened: a process that dies writes no error row.

**What the tests prove.** `tests/shell/test-crash-*.sh` start a server, kill it with `SIGKILL` in the middle of each
operation, start it again on the same data directory and run the same call again. On MySQL 8.4 and MariaDB 11.4,
for the crash points below, no row was lost or duplicated (row count and `CRC32` sum equal), `part_config` and the
partition list were consistent, and the same call, or the recovery in the table, converged. Other servers (MariaDB
10.11, MySQL 8.0) and other crash points are not measured. A server without atomic DDL can leave a partition `ALTER`
half done: compare `SHOW CREATE TABLE` with `part_config` before you run anything.

**Check.**

```sql
SELECT id, logged_at, action, status, message FROM partman.part_log ORDER BY id DESC LIMIT 20;
SELECT table_name, partition_data_in_progress, partition_data_position FROM partman.part_config WHERE partition_data_in_progress = 1;
SELECT partition_name, status, rows_table, rows_exported, error FROM partman.part_export WHERE status <> 'verified';
SELECT TABLE_SCHEMA, TABLE_NAME, TABLE_ROWS FROM information_schema.TABLES
 WHERE TABLE_SCHEMA = 'app' AND (TABLE_NAME LIKE '%\_old' OR TABLE_NAME LIKE '%\_new' OR TABLE_NAME LIKE 'events\_p%');
SHOW CREATE TABLE app.events;
```

**What you may find, and what to do.**

| Operation | State after the restart | Recovery |
|---|---|---|
| `run_maintenance` (premake `REORGANIZE`, retention `EXCHANGE`) | Each partition `ALTER` is done or rolled back as a whole; steps finished before the crash stay. No row lost. An empty archive table `<table>_<partition>` may exist next to a table that still holds the partition (the crash came after `CREATE TABLE ... LIKE`, before the `EXCHANGE`). | Run `CALL partman.run_maintenance();` again. An empty archive table of the same shape is reused; a non-empty one is refused (see "Retention did not drop anything"). The second run changes nothing. |
| `partition_data_proc` (copy of a source table, or drain of `pmax`) | Only whole batches landed (one transaction each). `partition_data_in_progress` is 1 and the position is kept. Nothing is locked. | Call it again with the same arguments: it resumes. Do not drop the target to start over. |
| `convert_cutover`, crash before the `RENAME` (for example while it waits for a metadata lock) | Nothing changed: both tables keep their names and rows, `part_config` still names `<t>_new`, no `<t>_old`. | Run the same call again. |
| `convert_cutover`, crash after the `RENAME` (during the tail copy) | The swap is whole (the `RENAME` is one atomic statement): `<t>` is the partitioned table, `<t>_old` the plain one with every row. `part_config` names `<t>` (*Since 1.3.0.* Up to 1.2.0 it still names `<t>_new`) and there is no `done` row for `convert_cutover` in `part_log`; the same call again is refused. Do not drop `<t>_old`. The partitioned table holds part of the tail. | `CALL partman.convert_cutover('app.events', 'app.events_new', '{"rollback": true}');` swaps back with every row. Then finish the copy and call `convert_cutover` again, as in "After the rollback of a crashed cutover" below. |
| `export_partition` to `file:///` | A partial file is left, and the manifest row is `exported`, never `verified`. A call without `overwrite` is refused (a manifest row exists). With `overwrite` the server refuses to write over the partial file (`INTO OUTFILE` never replaces a file): the row becomes `failed`, `error` says the file exists. | Remove the partial file on the server host, then call `export_partition` with `{"overwrite": true}`; the row ends `verified` with the row count. Check `rows_exported` against the table. |
| `restore_partition` (MariaDB: the load runs inside the call) | The `LOAD DATA` is one transaction and is rolled back: the archive table exists and is empty, or does not exist. No `ok` row of action `restore` in `part_log`. The export manifest is untouched. | Call it again with `{"replace": true}` (without it an existing table is refused). The call counts the rows against the manifest before it logs `ok`. If `<name>_mpmold` exists, the call is refused: check which table holds the data, then call with `{"verify": true}`, or drop one table and rename the other by hand. |

On MySQL `restore_partition` does not load inside the call (error 1295), so that crash point does not exist there;
the client runs the `LOAD DATA`. That case is not covered by a crash test; if the server dies during that load, use
`replace` and let the call verify the row count. While `<name>_mpmold` exists, only a `verify` call is accepted.

**After the rollback of a crashed cutover.** If the application wrote to `<t>` after the restart, the rollback can
stop with `partman: rollback done but the tables differ`. The names are already swapped back: `<t>` is the plain
table, and `part_config` names `<t>_new`. The rows the application inserted were copied back to `<t>`.
Updates and deletes made on the partitioned table are not copied back: deleted rows are still in `<t>`, and the
difference is reported. Compare those rows before you continue. `<t>_new` lacks the rows the tail had not copied yet. Do not call
`convert_cutover` at once: its check before the swap refuses. Copy the missing rows, compare, then call it:

```sql
CALL partman.partition_data_proc('app.events_new', 'app.events', NULL);
-- while the application writes, compare only the rows below an id already copied:
-- CALL partman.convert_verify('app.events', 'app.events_new', '{"where": "id < 1000000"}');
CALL partman.convert_verify('app.events', 'app.events_new', NULL);
CALL partman.convert_cutover('app.events', 'app.events_new', NULL);
```

If a table is in a state this page does not list, do not run `run_maintenance` on it until you know whether the rows
are in the table, in an archive table or in `<t>_old`; count them in each place first.

See [best_practices.md](best_practices.md), [migrate_to_partman.md](migrate_to_partman.md) and
[tiered_storage.md](tiered_storage.md).

## An upgrade left a version mismatch

**Symptom.** `SELECT partman.version()` does not return the version of the file you loaded, or loading the install
file stopped with `partman: part_config has an older layout; apply updates/mysql_partman--<from>--<to>.sql first`.

**Check.**

```sql
SELECT partman.version();
```

The failed load changed nothing, so the version is still the old one. The guard (`sql/guards.sql`) checks the layout
in this order, and the first missing item names the script to apply. In `part_config`, the columns
`maintenance_last_run` (`0.2.0--0.3.0`), `partition_method` (`0.4.0--0.5.0`), `partition_data_in_progress`
(`0.5.0--0.6.0`), `datetime_string` (`0.6.0--0.7.0`) and `time_decoder` (`0.8.0--0.9.0`). Then the index
`ix_config_run` on `part_log` (`0.8.0--0.9.0`). Last, the column `export_warm_retention` of `part_config`
(`1.0.0--1.1.0`).

```sql
SHOW COLUMNS FROM partman.part_config WHERE Field IN
  ('maintenance_last_run', 'partition_method', 'partition_data_in_progress', 'datetime_string',
   'time_decoder', 'export_warm_retention');
SHOW INDEX FROM partman.part_log WHERE Key_name = 'ix_config_run';
```

**Fix.** Run `bin/upgrade.sh -- -h HOST -u USER -p`, which applies every update file from the installed version
and then the install file. By hand: apply the files in `updates/` in order starting at the one whose `<from>` is
your installed version, then `dist/mysql_partman--1.3.0.sql`, then check `SELECT partman.version();` again. Do it
on the primary only. The steps 0.7.0 to 0.8.0, 0.9.0 to 1.0.0, 1.1.0 to 1.2.0 and 1.2.0 to 1.3.0 change no table layout. If the mismatch comes from a
dist file built with another definer, rebuild with the same `--definer` and load that file.

See [upgrading.md](upgrading.md).

## A replica differs from the source

**Symptom.** `SHOW CREATE TABLE` or the partition list of a managed table is not the same on a replica, a
replicated `ALTER` fails on the replica, or lag grows after a partition change.

**Check.** Run on both servers and compare:

```sql
SHOW CREATE TABLE app.events;
SELECT PARTITION_NAME, PARTITION_DESCRIPTION, TABLE_ROWS FROM information_schema.PARTITIONS
 WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'events' ORDER BY PARTITION_ORDINAL_POSITION;

-- on each server: is something other than the source running maintenance?
SELECT @@GLOBAL.read_only, @@GLOBAL.super_read_only;
SELECT EVENT_NAME, STATUS FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman';
SELECT logged_at, action, status, statement FROM partman.part_log ORDER BY id DESC LIMIT 30;
```

Partition DDL replicates as statements and assumes the same layout on both sides. A different layout comes from
maintenance that also ran on the replica (a replica that is not read only, or `skip_read_only` set to `off`), from
partition DDL run on the replica by hand, from a replication filter that drops only part of the statements, or from
a failover where the old primary was not yet read only. Lag after a partition change comes from `REORGANIZE` of
rows (a non-empty `pmax`, `partition_gap_fill`) or a replica-side metadata lock.

**Fix.** Make the replica read only (`SET GLOBAL super_read_only = ON` by an administrator) and disable its
event (`ALTER EVENT partman.run_maintenance_event DISABLE;`), leave `skip_read_only` as `on`, and stop partition DDL
on the replica. mysql_partman has no support for a replica with its own layout or its own retention, and no tool
that repairs a layout that has already diverged. For lag, keep `pmax` empty (`CALL partman.check_default(1);`), keep
`pmax_repair_max_rows` small on replicated tables, and look for a blocking session on the replica
(`SELECT * FROM sys.schema_table_lock_waits;`).

See [replication.md](replication.md), [cookbook.md](cookbook.md#8-after-a-failover-or-promoting-a-replica) and
[concurrency.md](concurrency.md#replication).
