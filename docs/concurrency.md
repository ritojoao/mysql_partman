# Concurrency

How mysql_partman behaves when things run at the same time: its own locks, metadata locks, two maintenance
runs, online schema change tools, backups and replication. Statements marked *(code)* are read from `sql/`.

## Locks

mysql_partman takes named locks with `GET_LOCK`. They are local to one server, and they are
released when the session ends or on an error *(code)*.

| Lock name | Taken by | Timeout | On timeout |
|---|---|---|---|
| `partman.maintenance` | `run_maintenance`, `run_maintenance_table` (through `_run_maintenance`); `run_maintenance_schema` waits setting `schema_lock_wait` | 0 s (`schema_lock_wait`, 60 s by default, for one schema) | Skips: logs one `skip` row ("another maintenance run holds the lock") and returns without error. |
| `partman.maintenance` | `partition_gap_fill` (real run; a dry run takes no lock) | the table's `lock_wait_timeout` | Raises an error ("a maintenance run or another manual call holds the lock partman.maintenance; try again later"). |
| `partman.maintenance` | `drop_partition_time`, `drop_partition_id`, `drop_partition` | the table's `lock_wait_timeout` | Raises an error ("a maintenance run or another manual drop holds the lock partman.maintenance; try again later"). |
| `partman.maintenance` | `create_partition_time`, `create_partition_id` (real run) | the table's `lock_wait_timeout` | Raises an error ("a maintenance run or another manual call holds the lock partman.maintenance; try again later"). |
| `partman.maintenance` | `undo_partition`, `config_cleanup` | the table's `lock_wait_timeout` | Raises an error ("a maintenance run or another manual call holds the lock partman.maintenance; try again later"). |
| `partman.maintenance` | `export_partition`, `restore_partition` (real run; a dry run takes no lock), `record_export` | the table's `lock_wait_timeout` | Raises an error ("a maintenance run or another manual operation holds the lock partman.maintenance; try again later"). |
| `partman.maintenance` | `export_pending` (one lock for the whole run, over every table with an `export_target`) | setting `schema_lock_wait` seconds (60 by default, capped at 3600) | Raises the same error ("a maintenance run or another manual operation holds the lock partman.maintenance; try again later"). |
| `partman.maintenance` | `convert_cutover` (real run; a dry run takes no lock) | the `lock_wait_timeout` option, else the table's (clamped to 1..3600) | Raises an error ("a maintenance run or another manual call holds the lock partman.maintenance; try again later"). |
| `partman.async_queue` | `partition_data_async` | 5 s | Raises an error ("could not take the lock of the async queue; try again"). |
| `partman.async_worker` | `_async_worker` (the async event) | 0 s | Returns silently: one worker tick runs per server at a time. |
| `partman_data_<id>` (`<id>` is the `part_config.id`) | `partition_data_proc`, `undo_partition_proc`, `undo_partition`, `drop_partition_time`, `drop_partition_id`, `drop_partition`, `partition_gap_fill`, `create_partition_time`, `create_partition_id` (real runs; not the bulk call of `partition_data_proc`) | 0 s | Raises an error ("another partition_data_proc or undo_partition_proc is running for this table"). |
| `partman_data_<id>` | `convert_cutover` (real run; after `partman.maintenance`) | 0 s | Raises an error ("partition_data_proc is running on this table; wait for it to finish"). |
| `partman_data_<id>` | `_maintain_one` (every table of `run_maintenance`, `run_maintenance_schema`, `run_maintenance_table`; a dry run only tests `IS_FREE_LOCK`) | 0 s | Skips the table with a `skipped` row in `part_log` ("table skipped: partition_data_proc or undo_partition_proc is running"); the next run picks it up. |

The scheduled run takes the lock for the whole run, over every table. `partition_gap_fill` shares the name, so
it also waits for a scheduled run, up to the table's `lock_wait_timeout`. The manual drops share it too, and so do `undo_partition` and `config_cleanup`: they block
behind a scheduled run, and raise the error above when it lasts longer than the timeout. `create_partition_time` and `create_partition_id` take it as well. All of these
(`undo_partition`, the drops, `partition_gap_fill`, `create_partition_*`) also take `partman_data_<id>` (after
`partman.maintenance`, 0 s wait). They refuse at once while `partition_data_proc` or `undo_partition_proc` runs on
the same table ("another partition_data_proc or undo_partition_proc is running for this table"), and also when one
of them is unfinished ("partition_data_proc or undo_partition_proc has not finished on this table"). The dry run of
the drops and of `partition_gap_fill` takes no lock, but it still checks the in-progress flags.

`export_partition`, `restore_partition`, `record_export` and `export_pending` share `partman.maintenance` too, so
they wait for a scheduled run and raise the error above when it lasts longer than the timeout. They do not take
`partman_data_<id>`. `convert_cutover` takes both locks, `partman.maintenance` first, so maintenance never works on
the tables between the two renames. The dry run of `export_partition`, `restore_partition` and `convert_cutover`
takes no lock.

**Finding the holder.** `SELECT IS_USED_LOCK('partman.maintenance');` returns the connection id of the session
that holds the lock, or `NULL` when it is free. Look that id up in `SHOW PROCESSLIST` to see whether it is a
scheduled run (wait for it) or a stuck session (retry the call after it ends). The same works for the other names.

### `lock_wait_timeout`

Every table has a `part_config.lock_wait_timeout` (seconds) and `lock_retries` / `lock_retry_sleep`.
`_create_partition` reads the table's value and sets `SESSION lock_wait_timeout` just before its `ALTER TABLE`,
then restores the caller's value afterwards. Its exit handler restores it also when the statement fails, so a
failed call does not leave your session with the changed value *(code)*. `_run_maintenance`, `undo_partition`,
`partition_data_proc` and `undo_partition_proc` do the same. A DDL that fails with error 1205 (lock wait
timeout) or 1213 (deadlock) is retried `lock_retries` times, with `lock_retry_sleep` seconds between attempts,
and each retry is logged with status `retry` (`_exec`).

Three caps keep a typo from stalling the run. `lock_retries` above 100 counts as 100, and `lock_retry_sleep`
above 3600 counts as 3600 seconds. `lock_wait_timeout` is clamped to 1..3600: a larger value counts as 3600
and 0 counts as 1. The clamp applies to the `SESSION lock_wait_timeout` and to the `GET_LOCK` wait of
`partition_gap_fill`, the manual drops, `undo_partition` and `config_cleanup`. The table's value is clamped the
same way in `create_partition`, `create_parent` (partition creation), `run_analyze`, `partition_data_proc` and
`undo_partition_proc`. `_exec` also deallocates its
prepared statement when the DDL fails, so a failed call leaves nothing prepared in the session.

### Metadata locks

`ALTER TABLE ... ADD PARTITION`, `DROP PARTITION`, `REORGANIZE PARTITION` and `EXCHANGE PARTITION` need an
exclusive metadata lock (MDL) on the table, for a moment at the start and at the end. The lock request waits
behind every open transaction that has touched the table, and while it waits, new statements on that table
queue behind it. One forgotten `BEGIN` or a long report can therefore block maintenance, and then the table.

- Maintenance skips a table while a transaction open longer than `long_trx_threshold` (default 60 s) holds a
  lock there *(code, `_maintain_core`)*, and logs why.
- That skip applies only to `run_maintenance`, `run_maintenance_table` and `run_maintenance_schema`, per table,
  through `_maintain_core`. `drop_partition_*`, `partition_gap_fill`, `undo_partition`, `partition_data_proc` and
  `undo_partition_proc` do not run it (`undo_partition` runs `REMOVE PARTITIONING`, which waits for the MDL like the
  drops), so a manual call behind a forgotten `BEGIN` queues for the MDL up to the
  table's `lock_wait_timeout`, and new queries queue behind it. Before a manual call, check
  `performance_schema.metadata_locks` (below), and keep the table's `lock_wait_timeout` short.
- To find the blocker:

  ```sql
  SELECT * FROM performance_schema.metadata_locks
   WHERE OBJECT_SCHEMA = 'app' AND OBJECT_NAME = 'events';
  SELECT * FROM sys.schema_table_lock_waits;
  ```

  `sys.schema_table_lock_waits` names the waiting and the blocking session (`sql_kill_blocking_connection`).
  `performance_schema.metadata_locks` needs the `wait/lock/metadata/sql/mdl` instrument, on by default in
  MySQL 8.0.
- A shorter `lock_wait_timeout` on the table makes the ALTER give up and retry rather than queue. See
  [best_practices.md](best_practices.md#metadata-locks-are-the-real-risk).

### Which partition DDL blocks what

InnoDB, MySQL 8.0 and 8.4, as in [best_practices.md](best_practices.md#know-what-each-ddl-costs). The DML column follows the "Permits DML" column of the online DDL table for partitioning operations in the MySQL 8.4 manual; the manual does not name the metadata lock types, so that column is a description, not a quote:

| Statement | Metadata lock | Rows of the table during the statement | Copies rows |
|---|---|---|---|
| `ADD PARTITION` (RANGE/LIST) | waits for open transactions that touched the table, then exclusive for a moment at the start and end | usually reads and writes continue | no |
| `DROP PARTITION` | same | usually reads and writes continue | no |
| `EXCHANGE PARTITION` | same | usually reads and writes continue | no (validates the rows; mysql_partman does not use `WITHOUT VALIDATION`) |
| `REORGANIZE PARTITION` | same | usually reads only | yes, the partitions it reorganizes |

In every case the lock request queues behind open transactions and the statements that arrive after it queue
behind the request, so a short `lock_wait_timeout` matters more than the statement's own duration. The table
is a guide, not a measurement; `DROP` and `EXCHANGE PARTITION` can hold stronger locks than shown, so test on a copy of your table: the exact behavior depends on the server version and the table (check the
manual for your version). Partition DDL on a table has no effect on other tables.

## Two maintenance runs at once

The hourly event and a manual `CALL partman.run_maintenance()` (or `run_maintenance_table`) can overlap.
The first takes `partman.maintenance` with a timeout of 0. The second does not wait: it logs a `skip` row,
"another maintenance run holds the lock", and returns with no error *(code)*. Nothing is done twice. The
`run_id` of a run is chosen under the lock, so two runs never share one. A manual call that you need to see
finish must be repeated after the other run ends; check `partman.part_log` for the `skip` row.
A run for one schema (`run_maintenance_schema`, the per-schema event) waits up to setting `schema_lock_wait`
seconds (60 by default) for the lock before it skips, so two schema events scheduled at the same minute both
run, one after the other. Raise it when one schema's run takes longer than a minute; 0 makes it skip at once.
The wait is capped at 3600 seconds: a larger value counts as 3600.
A table whose `partman_data_<id>` lock is held (a `partition_data_proc` or `undo_partition_proc` is running) is
skipped by the run with a `skipped` row, and picked up by the next run.

## Online schema change tools

gh-ost, pt-online-schema-change and Spirit copy a table into a shadow table and swap the names. While one runs
on a managed table, stop partman from touching it:

```sql
UPDATE partman.part_config SET automatic_maintenance = 0
 WHERE table_schema = 'app' AND table_name = 'events';
```

After the cut-over, set it back to 1 and run `CALL partman.run_maintenance_table('app.events', NULL, 0)` once.
Partitions created or dropped on the original during the copy may be missing from the shadow table or come
back after the swap, depending on the tool. Rows for a period without a partition land in `pmax`. Details and
the premake step: [replication.md](replication.md#online-schema-change-tools).

`run_maintenance_table` ignores `automatic_maintenance`, so a manual call by name still runs on a table that
you disabled.

## Backups

- **`mysqldump --single-transaction`** takes no table locks, but a DDL on a table during the dump invalidates
  its consistent snapshot: the dump can fail with "Table definition has changed, please retry transaction".
  Maintenance DDL (new partitions, retention) during a dump is the usual cause.
- **XtraBackup with `--lock-ddl`** blocks DDL for the duration of the backup, so maintenance waits (and
  retries, then fails on `lock_wait_timeout`) until the backup ends.
- Schedule maintenance outside the backup window, or disable the event for the window:

  ```sql
  ALTER EVENT partman.run_maintenance_event DISABLE;
  -- after the backup
  ALTER EVENT partman.run_maintenance_event ENABLE;
  ```

## Replication

Run maintenance on the primary only. `run_maintenance()` returns at once, logging a `skipped` row, on a
read-only server while the setting `skip_read_only` is `on`. The lock `partman.maintenance` is local to one
server. See [replication.md](replication.md).

## Names with dots and backticks

Names with dots, backticks and spaces are accepted when written in the `` `schema`.`table` `` form, with a
doubled backtick for a backtick. The same name parser (`_split_name`) is used by every procedure, so two tables
whose names only differ in where the dot falls (schema `a.b` with table `c`, schema `a` with table `b.c`) are
never confused. [mysql_partman.md#table-names](mysql_partman.md#table-names) has the rules.
