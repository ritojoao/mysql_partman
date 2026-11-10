# Concurrency

How mysql_partman behaves when things run at the same time: its own locks, metadata locks, two maintenance
runs, online schema change tools, backups and replication. Statements marked *(code)* are read from `sql/`.

## Locks

mysql_partman takes three kinds of named locks with `GET_LOCK`. They are local to one server, and they are
released when the session ends or on an error *(code)*.

| Lock name | Taken by | Timeout | On timeout |
|---|---|---|---|
| `partman.maintenance` | `run_maintenance`, `run_maintenance_table` (through `_run_maintenance`) | 0 s | Skips: logs one `skip` row ("another maintenance run holds the lock") and returns without error. |
| `partman.maintenance` | `partition_gap_fill` (real run; a dry run takes no lock) | the table's `lock_wait_timeout` | Raises an error ("a maintenance run or another manual call holds the lock partman.maintenance; try again later"). |
| `partman_data_<id>` (`<id>` is the `part_config.id`) | `partition_data_proc`, `undo_partition_proc` | 0 s | Raises an error ("another partition_data_proc or undo_partition_proc is running for this table"). |

The scheduled run takes the lock for the whole run, over every table. `partition_gap_fill` shares the name, so
it also waits for a scheduled run, up to the table's `lock_wait_timeout`.

### `lock_wait_timeout`

Every table has a `part_config.lock_wait_timeout` (seconds) and `lock_retries` / `lock_retry_sleep`.
`_create_partition` reads the table's value and sets `SESSION lock_wait_timeout` just before its `ALTER TABLE`,
then restores the caller's value afterwards. Its exit handler restores it also when the statement fails, so a
failed call does not leave your session with the changed value *(code)*. `_run_maintenance`, `undo_partition`,
`partition_data_proc` and `undo_partition_proc` do the same. A DDL that fails with error 1205 (lock wait
timeout) or 1213 (deadlock) is retried `lock_retries` times, with `lock_retry_sleep` seconds between attempts,
and each retry is logged with status `retry` (`_exec`).

### Metadata locks

`ALTER TABLE ... ADD PARTITION`, `DROP PARTITION`, `REORGANIZE PARTITION` and `EXCHANGE PARTITION` need an
exclusive metadata lock (MDL) on the table, for a moment at the start and at the end. The lock request waits
behind every open transaction that has touched the table, and while it waits, new statements on that table
queue behind it. One forgotten `BEGIN` or a long report can therefore block maintenance, and then the table.

- Maintenance skips a table while a transaction open longer than `long_trx_threshold` (default 60 s) holds a
  lock there *(code, `_maintain_core`)*, and logs why.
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

## Two maintenance runs at once

The hourly event and a manual `CALL partman.run_maintenance()` (or `run_maintenance_table`) can overlap.
The first takes `partman.maintenance` with a timeout of 0. The second does not wait: it logs a `skip` row,
"another maintenance run holds the lock", and returns with no error *(code)*. Nothing is done twice. The
`run_id` of a run is chosen under the lock, so two runs never share one. A manual call that you need to see
finish must be repeated after the other run ends; check `partman.part_log` for the `skip` row.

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

## Known limitations

These are tested as refusals in `tests/test-odd-identifiers.sql` (cases 9 and 10) and not fixed.

- **A dot in a schema or table name.** The qualified name is split on the first dot
  (`_create_partition.sql:66-67`), so `` `a.b`.`c` `` is read as schema `a`, table `b.c` and the call fails with
  "table not found".
- **A backtick in a name.** `REPLACE(..., '`', '')` strips it, so `` `t``x` `` is read as `tx` and is not found.
- **`_config_id` ambiguity.** `_config_id` (`sql/functions/_config_id.sql:9`) and `_run_maintenance` compare
  `CONCAT(table_schema, '.', table_name)` with the name given, backticks removed. Schema `a.b` with table `c`
  and schema `a` with table `b.c` both give `a.b.c`, so `undo_partition`, `run_maintenance_table` and the other
  procedures that use it can pick the wrong table, or one of the two when both are managed. Avoid managing tables
  whose names contain dots or backticks.
