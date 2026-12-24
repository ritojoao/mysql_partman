# DBA cookbook

Short operational recipes: a problem, the commands, how to check. They add to
[mysql_partman_howto.md](mysql_partman_howto.md) and [faq.md](faq.md); the reference is
[mysql_partman.md](mysql_partman.md). Table names are examples (`app.events`, a daily time table on
`created_at`). Table arguments are always `'schema.table'`.

Recipes that change data or drop things say so. Read the "Check first" step before the change.

- [1. Change the interval of a managed table](#1-change-the-interval-of-a-managed-table)
- [2. Raise premake before a traffic spike](#2-raise-premake-before-a-traffic-spike)
- [3. Restore an archived partition](#3-restore-an-archived-partition)
- [4. Pause maintenance for one table](#4-pause-maintenance-for-one-table)
- [5. Pause everything](#5-pause-everything)
- [6. Approaching 8192 partitions](#6-approaching-8192-partitions)
- [7. Rows landing in pmax](#7-rows-landing-in-pmax)
- [8. After a failover or promoting a replica](#8-after-a-failover-or-promoting-a-replica)
- [9. Read part_log for failures](#9-read-part_log-for-failures)
- [10. Uninstall but keep the partitions](#10-uninstall-but-keep-the-partitions)
- [11. Upgrade](#11-upgrade)
- [12. One maintenance event per schema](#12-one-maintenance-event-per-schema)
- [13. Backup window](#13-backup-window)
- [14. Scheduler checklist for source and replica](#14-scheduler-checklist-for-source-and-replica)

## 1. Change the interval of a managed table

**When.** A table partitioned by day should get monthly partitions from now on.

There is no procedure for this. The reference says that changing `partition_interval` in `part_config`
with a plain `UPDATE` applies to partitions created from then on; existing partitions keep their bounds
([part_config](mysql_partman.md#part_config), [faq](faq.md#how-do-i-change-the-interval-or-premake-of-a-table-already-managed)).
Do not change `partition_type`, `partition_method` or `control_column`.

```sql
-- 1. see the current layout
CALL partman.show_partitions('app.events', 'DESC');

-- 2. change the interval (format: '<n> <unit>' for time, an integer for id)
UPDATE partman.part_config SET partition_interval = '1 month'
 WHERE table_schema = 'app' AND table_name = 'events';

-- 3. preview: nothing changes, the statements go to part_log and the result set
CALL partman.run_maintenance_table('app.events', NULL, 1);
```

If the preview is not what you want, put the old value back (`'1 day'`) before the next hourly run, or set
`automatic_maintenance = 0` first (recipe 4) and do the update after the preview.

If you want a clean layout instead, the safe path is to stop managing the table and register it again:
`CALL partman.config_cleanup('app.events')` leaves the partitions and the data as they are, and the table
can then be adopted again with `create_partition` ([adopting a table](mysql_partman_howto.md#adopting-a-table-that-is-already-partitioned)).
`undo_partition` removes the partitioning with a blocking table copy; use it only when you need an
unpartitioned table in between.

**Check.** After the real run, `CALL partman.show_partitions('app.events', 'DESC');` shows the new bounds,
and `SELECT * FROM partman.status WHERE table_name = 'events';` shows `last_status` `ok`.
Old daily partitions are not merged. Retention still removes them one by one, by their bounds.

## 2. Raise premake before a traffic spike

**When.** A launch or a batch load needs more partitions ready than the usual `premake`.

```sql
UPDATE partman.part_config SET premake = 30
 WHERE table_schema = 'app' AND table_name = 'events';

CALL partman.run_maintenance_table('app.events', NULL, 1);   -- preview
CALL partman.run_maintenance_table('app.events', NULL, 0);   -- do it now
```

One run creates at most `max_partitions_per_run` (default 100) partitions; above that it logs an `alert` and
creates nothing. Raise that column too if you need more. The table also never passes 8192 partitions (recipe 6).

**Check.**

```sql
SELECT `partitions`, premade, premake, partitions_left, last_status
  FROM partman.status WHERE table_schema = 'app' AND table_name = 'events';
```

`premade` should be about `premake`. Put `premake` back when the spike is over; extra partitions stay, and
nothing removes them except retention.

## 3. Restore an archived partition

**When.** Retention moved a partition into a table (`retention_keep_table = 1`, the default) and you need
its rows back in the partitioned table.

> **Warning.** `EXCHANGE PARTITION ... WITHOUT VALIDATION` does not check that the rows fit the partition.
> A row outside the range ends up in a partition it does not belong to and queries will miss it or find
> it twice. Check the range first, as below. Pause retention before you start, or the partition is
> exchanged out again on the next run.

**1. Pause retention** for the table (and note the old value):

```sql
SELECT retention, retention_keep_table, retention_schema FROM partman.part_config
 WHERE table_schema = 'app' AND table_name = 'events';

UPDATE partman.part_config SET retention = NULL      -- or: SET automatic_maintenance = 0
 WHERE table_schema = 'app' AND table_name = 'events';
```

With `automatic_maintenance = 0` premake stops too (recipe 4), so `retention = NULL` is the narrower choice.

**2. Find the archive table.** It is named `<table>_<partition>` (for `app.events` and partition
`p20261101`: `events_p20261101`), in `retention_schema`, or in the schema of the table when that is NULL. A name
over 64 characters is cut and holds 8 hex characters of a hash, so list instead of guessing:

```sql
SELECT TABLE_SCHEMA, TABLE_NAME, TABLE_ROWS FROM information_schema.TABLES
 WHERE TABLE_SCHEMA = 'archive' AND TABLE_NAME LIKE 'events\_p%';
```

If `retention_keep_index` was 0, the secondary indexes of the archive table were dropped. EXCHANGE needs the
same indexes on both tables, so recreate them on the archive table first.

**3. Check the rows fit** (here the day 2026-11-01, so `>= '2026-11-01'` and `< '2026-11-02'`). The result must be 0:

```sql
SELECT COUNT(*) FROM archive.events_p20261101
 WHERE created_at < '2026-11-01 00:00:00' OR created_at >= '2026-11-02 00:00:00';
```

**4. Recreate the range.** A RANGE table can only grow at the top, so a range below the oldest partition is
made by splitting the oldest one. The oldest partition has no lower bound; a REORGANIZE splits it and copies
its rows, blocking writes to it. Use a quiet time.

```sql
-- oldest partition is p20261105 (VALUES LESS THAN '2026-11-06'); recreate p20261101
ALTER TABLE app.events REORGANIZE PARTITION p20261105 INTO (
  PARTITION p20261101 VALUES LESS THAN ('2026-11-02'),
  PARTITION p20261105 VALUES LESS THAN ('2026-11-06'));
```

To restore several days, list one new partition per day, in order. For a partition in the middle of the
layout (a gap left by a hand-made change), use `ADD PARTITION` only if it is above the last bound; otherwise
REORGANIZE the partition that now covers the range. Use the bounds literal your table uses
(`SHOW CREATE TABLE app.events`; a `TIMESTAMP` table uses `UNIX_TIMESTAMP(...)` numbers).

**5. Swap the rows in:**

```sql
ALTER TABLE app.events EXCHANGE PARTITION p20261101 WITH TABLE archive.events_p20261101 WITHOUT VALIDATION;
```

The archive table is now empty and the partition holds the rows.

**6. Check, then resume retention.** The restored partition is older than the retention horizon, so the next
run with retention on would move it out again. Restore the old value only when you are done with the rows,
or set a retention long enough to keep them.

```sql
SELECT COUNT(*) FROM app.events PARTITION (p20261101);
SELECT COUNT(*) FROM archive.events_p20261101;           -- 0
```

Reference: [Retention](mysql_partman.md#retention), [faq](faq.md#where-do-archived-partitions-go-and-how-do-i-get-rid-of-them).

## 4. Pause maintenance for one table

**When.** An online schema change or a bulk load runs against the table and you do not want a premake or a
retention DDL in the middle.

```sql
UPDATE partman.part_config SET automatic_maintenance = 0
 WHERE table_schema = 'app' AND table_name = 'events';
```

`run_maintenance()` skips the table. `run_maintenance_table` ignores the flag, so a manual call still works.
Premake, pmax repair and retention are all paused: if the load needs partitions, create them first (recipe 2).
Maintenance also skips a table by itself while a transaction older than `long_trx_threshold` seconds holds a
metadata lock on it (a `skipped` row in `part_log`).

Resume:

```sql
UPDATE partman.part_config SET automatic_maintenance = 1
 WHERE table_schema = 'app' AND table_name = 'events';
CALL partman.run_maintenance_table('app.events', NULL, 1);   -- what it would catch up
```

**Check.** `SELECT table_name, automatic_maintenance, maintenance_last_run FROM partman.part_config;`
shows the flag; `maintenance_last_run` stops moving while paused.

## 5. Pause everything

**When.** A migration, an upgrade, or an incident where no partition DDL may run.

```sql
ALTER EVENT partman.run_maintenance_event DISABLE;
```

**Check.**

```sql
SELECT EVENT_NAME, STATUS, LAST_EXECUTED FROM information_schema.EVENTS
 WHERE EVENT_SCHEMA = 'partman';       -- STATUS = 'DISABLED'
```

A run already in progress finishes. An external scheduler that calls `partman.run_maintenance()` is a second
thing to stop. Resume with `ALTER EVENT partman.run_maintenance_event ENABLE;` and then
`CALL partman.run_maintenance();` once. A paused system is a risk for time tables: when premake runs out, rows go to
`pmax` (recipe 7).

## 6. Approaching 8192 partitions

**When.** MySQL allows 8192 partitions and subpartitions per table. Maintenance refuses to go past it.

**How you see it.**

```sql
SELECT table_schema, table_name, `partitions`, partitions_left, last_status
  FROM partman.status ORDER BY partitions_left LIMIT 10;

SELECT logged_at, table_schema, table_name, message FROM partman.part_log
 WHERE status = 'alert' AND message LIKE '%8192%' ORDER BY id DESC LIMIT 20;
```

`partitions_left` counts subpartitions too. The alert (action `premake`) reads `would exceed 8192 partitions ...;
nothing created`. See [faq](faq.md#what-is-the-8192-limit).

**What to do, mildest first.**

1. Lower `premake` if it is large (`UPDATE partman.part_config SET premake = 4 ...`).
2. Set or shorten `retention` so old partitions leave. Preview first:
   `CALL partman.run_maintenance_table('app.events', NULL, 1);` and read the `retention` rows.
3. A longer interval for new partitions (recipe 1). Existing ones stay.
4. Merge old partitions by hand. Only adjacent partitions can be merged, and the rows are copied while writes
   to those partitions are blocked. Take a backup or check the rows count before and after.

   ```sql
   SELECT SUM(TABLE_ROWS) FROM information_schema.PARTITIONS
    WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'events' AND PARTITION_NAME IN ('p20260101','p20260102','p20260103');

   ALTER TABLE app.events REORGANIZE PARTITION p20260101, p20260102, p20260103 INTO (
     PARTITION p202601a VALUES LESS THAN ('2026-01-04'));
   ```

   Pick a name that cannot clash with a name maintenance creates. Do not run `partition_gap_fill` on the
   merged partition: it splits partitions that span several intervals and would undo the merge (or refuse, at the limit).

**Check.** `partitions_left` grows and the next run logs no `alert`.

## 7. Rows landing in pmax

**When.** Maintenance did not run for longer than `premake` intervals, or a row arrived with a date in the future.
See [Rows ended up in pmax](mysql_partman_howto.md#rows-ended-up-in-pmax) and [faq](faq.md#rows-are-in-pmax-what-happens-and-what-do-i-do).

**Spot it.**

```sql
CALL partman.check_default(0);     -- one row per managed table with rows in pmax; empty = clean

SELECT PARTITION_NAME, TABLE_ROWS FROM information_schema.PARTITIONS
 WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'events' AND PARTITION_DESCRIPTION = 'MAXVALUE';
```

`TABLE_ROWS` is an estimate. `check_default(1)` counts exactly and reads all of `pmax`.

**Fix.**

- Up to `pmax_repair_max_rows` rows (default 100000): the next run creates the partitions the rows belong to.
  `CALL partman.run_maintenance_table('app.events', NULL, 0);` does it now.
- More rows: `CALL partman.partition_data_proc('app.events', NULL, '{"batch_size": 10000, "sleep": 1}');`
  drains `pmax` in slices; each slice is a REORGANIZE that blocks writes while it moves its rows. Use a quiet time.
  Stop with `"batches": N` and call again to resume.
- A far future date (year 2099) needs thousands of partitions; maintenance refuses and alerts. Fix or delete that
  row, then run maintenance.
- A partition that spans several intervals after the fix: `CALL partman.partition_gap_fill('app.events', 1);`
  shows the splits as a dry run.

**Check.** `CALL partman.check_default(0);` returns no row for the table.

## 8. After a failover or promoting a replica

**When.** A replica became the primary (or the old primary came back as a replica). Details in
[replication.md](replication.md#run-maintenance-on-the-primary-only).

On the new primary:

1. It is writable: `SELECT @@GLOBAL.read_only, @@GLOBAL.super_read_only, @@GLOBAL.innodb_read_only;` all 0. While any is 1 (or
   this is a Group Replication member that is not PRIMARY) and the setting `skip_read_only` is `on`,
   `run_maintenance()` returns at once with a `skipped` row. Leave
   `skip_read_only` as `on` on replicas.
2. The event is disabled on a replica; enable it:

   ```sql
   ALTER EVENT partman.run_maintenance_event ENABLE;
   SELECT EVENT_NAME, STATUS FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman';
   ```

   Also `event_scheduler = ON` on that server. With an external scheduler, point it at the new primary.
3. Look at what the old primary did last and what the new one would do:

   ```sql
   SELECT logged_at, table_name, action, status, message FROM partman.part_log ORDER BY id DESC LIMIT 30;
   CALL partman.run_maintenance_table('app.events', NULL, 1);   -- preview per table
   ```

   `partman.status` shows `last_status` and `seconds_since_last_run`.
4. The partitions of the two servers must be the same (DDL replicates as statements). If a run was in
   progress on the old primary when it failed, compare `SHOW CREATE TABLE` on both.

On the old primary: make it read-only first, and disable its event, so two servers do not run maintenance.

## 9. Read part_log for failures

```sql
-- the last errors and alerts
SELECT logged_at, table_schema, table_name, action, status, message
  FROM partman.part_log
 WHERE status IN ('error', 'alert') ORDER BY id DESC LIMIT 50;

-- retries (a lock wait timeout that was tried again) and skips
SELECT logged_at, table_name, action, status, message
  FROM partman.part_log
 WHERE status IN ('retry', 'skip', 'skipped') ORDER BY id DESC LIMIT 50;

-- everything one run did
SELECT * FROM partman.part_log
 WHERE run_id = (SELECT MAX(run_id) FROM partman.part_log) ORDER BY id;

-- tables with trouble now
SELECT table_schema, table_name, last_status, errors_24h, alerts_24h, seconds_since_last_run
  FROM partman.status WHERE last_status IN ('error', 'alert') OR errors_24h > 0;
```

A table with `skipped` rows naming a session is waiting for a long transaction (`long_trx_threshold`).
A `retry` followed by `ok` was a lock wait that passed; many of them: raise `lock_retries` or `lock_wait_timeout`
for the table. Rows older than `log_retention_days` (90) are purged by `run_maintenance()`, `run_maintenance_proc()` and `run_maintenance_schema()` (and the events that call them), not in a dry run and not for `run_maintenance_table` of one table (with `p_table` NULL it purges like `run_maintenance()`).
See [monitoring.md](monitoring.md).

## 10. Uninstall but keep the partitions

**When.** You stop using mysql_partman, and the tables stay partitioned.

> **Warning.** After the uninstall nothing creates new partitions. A time table keeps working until its
> last partition ends; rows past it go to `pmax` (the `MAXVALUE` partition) and pile up there, and a layout
> without `pmax` refuses the insert. Nothing applies retention any more. `part_log` and archive tables:
> the log goes with the schema; archive tables in other schemas stay.

**Check first.** List what is managed and archived, and keep the log if you want it:

```sql
SELECT table_schema, table_name, partition_interval, retention FROM partman.part_config;
CREATE TABLE backup_db.part_log_copy AS SELECT * FROM partman.part_log;     -- optional
```

**Then.** Drop the schema; it holds the routines, the event, the views and the config tables. The managed tables
are ordinary MySQL partitioned tables and keep their partitions and data:

```sql
-- optional, per table, before dropping: leaves the table exactly as it is
CALL partman.config_cleanup('app.events');

DROP SCHEMA partman;
```

**Check.** `SHOW CREATE TABLE app.events;` still shows the partitions. From here, add partitions yourself
(`ALTER TABLE ... REORGANIZE PARTITION pmax INTO (...)`) or run a cron job of your own.

## 11. Upgrade

See `docs/upgrading.md` ([upgrading.md](upgrading.md)).

## 12. One maintenance event per schema

**When.** Each application schema needs its own schedule or its own DEFINER (the counterpart of
`pg_partman_bgw.dbname` and `.role`).

```sql
CALL partman.maintenance_event_definition('{"schema": "app", "every": "15 MINUTE", "definer": "maint@10.0.%"}');
```

The procedure only returns the `CREATE EVENT` text (`event_sql`); run it yourself, as an account that may create
events in `partman`. Then stop the all-tables event so a table is not maintained twice:
`ALTER EVENT partman.run_maintenance_event DISABLE;`.

**Check.**

```sql
SELECT EVENT_NAME, DEFINER, STATUS, CONCAT(INTERVAL_VALUE, ' ', INTERVAL_FIELD) AS every_
  FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman';
```

## 13. Backup window

**When.** `xtrabackup` (with `--lock-ddl`) or `mysqldump --single-transaction` runs and a partition DDL in the
middle would make it wait or fail ([concurrency.md](concurrency.md#backups)).

```sql
ALTER EVENT partman.run_maintenance_event DISABLE;   -- before the backup starts
```

A run already in progress finishes first: before starting, check that `SELECT GET_LOCK('partman.maintenance', 0)` returns 1
(then `SELECT RELEASE_LOCK('partman.maintenance')`); 0 means a run holds it. To pause one table instead use recipe 4.
After the backup ends:

```sql
ALTER EVENT partman.run_maintenance_event ENABLE;
CALL partman.run_maintenance();      -- catch up on premake and retention
```

An external scheduler is a second thing to stop (recipe 5). Keep the window shorter than the premake covers:
`premake` partitions of the interval ahead, or rows land in `pmax` (recipe 7). Run this on the server where
the event is enabled, normally the primary.

**Check.** `information_schema.EVENTS` shows `DISABLED`, then `ENABLED`; the last `part_log` row of the run
is `ok`.

## 14. Scheduler checklist for source and replica

**When.** Setting up replication, or after a failover (recipe 8 has the steps; this is the list to tick).

| Setting | On the primary | On a replica | Where it is explained |
|---|---|---|---|
| `event_scheduler` | `ON` (parameter group on managed services) | may be `ON` | [replication.md](replication.md#the-event-on-replicas), [managed_services.md](managed_services.md) |
| event `partman.run_maintenance_event` | `ENABLED` | `SLAVESIDE_DISABLED` (`REPLICA_SIDE_DISABLED` since MySQL 8.2) after replication creates it; leave it | [replication.md](replication.md#the-event-on-replicas) |
| `read_only`, `super_read_only` | 0 | 1, so `run_maintenance()` skips with a `skipped` row | [replication.md](replication.md#run-maintenance-on-the-primary-only) |
| setting `skip_read_only` | `on` | `on` | same |
| `sql_log_bin` | leave at 1 | leave at 1: mysql_partman never sets it, and partition DDL must replicate | [replication.md](replication.md#different-layouts-or-retention-on-a-replica) |

After a promotion: enable the event on the new primary, disable it on the old one and make that server
read-only first. Install and updates run on the primary only. Compare `SHOW CREATE TABLE` on both servers
for each partitioned table when a run was cut short.
