# FAQ

Operational questions, with short answers. Each answer ends with a link to the reference section. Most answers
were written for 0.9.0. The install and upgrade steps are current for 1.3.0. For later features (cold-tier export,
the `time_zone` option) see [CHANGELOG.md](../CHANGELOG.md) and [mysql_partman.md](mysql_partman.md).

- [Tables and keys](#tables-and-keys)
- [Partitions, pmax and the limit](#partitions-pmax-and-the-limit)
- [Queries](#queries)
- [Time](#time)
- [Retention](#retention)
- [Locks and maintenance runs](#locks-and-maintenance-runs)
- [pg_partman, upgrades and other servers](#pg_partman-upgrades-and-other-servers)

## Tables and keys

### Why must the primary key contain the control column?

MySQL requires every `PRIMARY` and `UNIQUE` key of a partitioned table to contain every column of the
partitioning expression. `create_parent` checks this before any DDL and refuses a table that breaks it. Change
`PRIMARY KEY (id)` to `PRIMARY KEY (id, created_at)`.

```sql
CREATE TABLE app.events (
  id         BIGINT   NOT NULL AUTO_INCREMENT,
  created_at DATETIME NOT NULL,
  PRIMARY KEY (id, created_at)
);
```

Reference: [create_parent](mysql_partman.md#create_parent), [best_practices.md](best_practices.md#choosing-the-key-and-the-interval).

### Can I keep a unique key on another column?

Only together with the control column. A key such as `UNIQUE (order_no)` is refused by MySQL on a partitioned
table; `UNIQUE (order_no, created_at)` is accepted and no longer makes `order_no` unique: the same value can
appear under another date. `check_unique` lists every key and says whether the control column is in it and
whether it is the only column.

```sql
CALL partman.check_unique('app.events');
```

To look for duplicates run `SELECT order_no, COUNT(*) FROM app.events GROUP BY order_no HAVING COUNT(*) > 1`.

Reference: [check_unique](mysql_partman.md#check_unique).

### Why are foreign keys not supported?

MySQL does not allow foreign keys on partitioned tables, neither from them nor to them (error 1506).
`create_parent` refuses a table that has a foreign key in either direction. Enforce the relation in the
application, or do not partition that table.

Reference: [create_parent](mysql_partman.md#create_parent), [usage guide](usage.md#mysql-constraints-the-design-works-around).

### Can I partition a table that already has data?

Yes, since 0.6.0, with a blocking copy. `create_parent` needs an empty, unpartitioned table, or one that is already
partitioned in a layout mysql_partman understands (it is then adopted unchanged). On a table with rows
`create_partition` refuses unless the option `allow_copy` is set; then `PARTITION BY` copies the table once and
blocks writes while it runs. `partition_data_proc` then moves rows out of `pmax` or a source table in batches.
For a large live table use gh-ost, pt-online-schema-change or Spirit with the `PARTITION BY` clause that
`dump_partitioned_table_definition` writes, then adopt the result.

Reference: [Adopting an already partitioned table](mysql_partman.md#adopting-an-already-partitioned-table),
[Partitioning an existing table](mysql_partman.md#partitioning-an-existing-table),
[replication.md](replication.md#online-schema-change-tools).

## Partitions, pmax and the limit

### What is the 8192 limit?

MySQL allows at most 8192 partitions per table (subpartitions included). Maintenance refuses to create a
partition that would pass it: it logs an `alert` ("would exceed 8192 partitions") and creates nothing.
`status.partitions_left` shows the distance.

```sql
SELECT table_schema, table_name, `partitions`, partitions_left
  FROM partman.status
 ORDER BY partitions_left;
```

A table of 1-hour partitions with 90 days of history has about 2200 partitions. Set a retention, or a wider
interval, long before the limit.

Reference: [status](mysql_partman.md#status), [best_practices.md](best_practices.md#when-partitioning-pays-off).

### Why is there a pmax partition?

MySQL RANGE partitioning has no DEFAULT partition. `pmax VALUES LESS THAN (MAXVALUE)` is the last partition so
that an insert never fails with error 1526 when maintenance falls behind. Premake splits it while it is empty,
which only changes metadata. Tables created with the option `"pmax": false`, and LIST layouts, have none and
are grown with `ADD PARTITION`; an insert past the last bound then fails.

Reference: [The catch-all partition](architecture.md#the-catch-all-partition),
[Layouts without pmax](mysql_partman.md#layouts-without-pmax).

### Rows are in pmax. What happens and what do I do?

The run logs an `alert`. Up to `pmax_repair_max_rows` rows (default 100000) the next run creates the
partitions that cover them in the same `REORGANIZE`, which copies those rows once and blocks writes to them for
that moment. Above the limit nothing is reorganized and no partition is added, until `pmax` is drained.
Find the rows, and fix whatever made them late (the scheduler, a too-small `premake`, or a date in the future):

```sql
CALL partman.check_default(1);                 -- exact count per table
SELECT table_schema, table_name, pmax_rows_estimate FROM partman.status WHERE pmax_rows_estimate > 0;
```

Reference: [check_default](mysql_partman.md#check_default), [What a run does](mysql_partman.md#what-a-run-does),
[monitoring.md](monitoring.md#what-can-go-wrong).

### A row with a date far in the future is in pmax. Why does maintenance refuse?

To cover it, premake would need one partition for every interval up to that date. `max_partitions_per_run`
(default 100) stops that: the run logs an `alert` and creates nothing. Fix or delete the row, or raise the limit
if the partitions are wanted.

Reference: [part_config](mysql_partman.md#part_config), [The catch-all partition](architecture.md#the-catch-all-partition).

### How do I drain a large pmax?

`CALL partman.partition_data_proc('app.events', NULL, '{"batch_size": 10000, "sleep": 1}');` empties `pmax` in slices.
`batch_size` may be smaller than the rows of one partition; the drain stays correct and a second call is a no-op. The
default method `reorganize` blocks writes to the rows of each slice, `"method": "stage"` goes through a staging table.
A stopped drain (`"batches": N`, a failure, a dead session) resumes with the same call; rows that reached `pmax` meanwhile
are drained too. Pinned by `test-dflt-drain-small-batch.sql` and `test-dflt-resume-interrupted.sql`.

Reference: [Rows are piling up in pmax](troubleshooting.md#rows-are-piling-up-in-pmax),
[partition_data_proc](mysql_partman.md#partition_data_proc).

### My maintenance does not create partitions after the server was down. Why?

The run needs more partitions than `max_partitions_per_run` (default 100), so it logs an `alert` and creates nothing,
on every run, until the limit is raised. Raise it once, run maintenance once, and every partition up to now plus `premake`
is created without a hole.

Reference: [Maintenance created nothing after a long stop](troubleshooting.md#maintenance-created-nothing-after-a-long-stop).

### A partition has a name that does not match its bound. Is that a problem?

The product goes by the bound, not by the name: gap fill plans nothing, maintenance neither fails nor duplicates, and rows stay
put. It does not report the odd name, so look for it with `show_partitions` before using retention or a drop by name
(not reported as an alert; the test for that is still pending).

Reference: [A partition name does not match its bound](troubleshooting.md#a-partition-name-does-not-match-its-bound).

### How do I split a partition that spans several intervals?

`partition_gap_fill` splits partitions wider than the interval with `REORGANIZE PARTITION`. Splitting a
partition that holds rows copies them and blocks writes to it, so run the dry run first. A partition with more
than `pmax_repair_max_rows` rows is left as it is, with an `alert`.

```sql
CALL partman.partition_gap_fill('app.events', 1);   -- dry run
```

Reference: [partition_gap_fill](mysql_partman.md#partition_gap_fill).

### How do I change the interval or premake of a table already managed?

`UPDATE partman.part_config`. A new `premake` applies at the next run. A new `partition_interval` applies to
partitions created from then on; existing partitions keep their bounds. Do not change `control_column`,
`partition_type` or `partition_method`: stop managing the table and register it again.

```sql
UPDATE partman.part_config SET premake = 8 WHERE table_schema = 'app' AND table_name = 'events';
```

Reference: [part_config](mysql_partman.md#part_config).

### How do I choose the interval?

One partition should be the unit you drop or archive. Keep the active partition's indexes in the buffer pool.
Aim for tens to a few hundred partitions. Daily or monthly fits most tables; hourly only for very high volume
with a short retention. Count the rows per period first:

```sql
SELECT DATE(created_at) AS day, COUNT(*) AS n
  FROM app.events
 WHERE created_at >= NOW() - INTERVAL 14 DAY
 GROUP BY day ORDER BY day;
```

Then work out the partitions: `retention / interval + premake + 2` (the current one and `pmax`). 90 days of
daily partitions is about 96, 90 days of hourly partitions about 2170. Retention can only remove whole
partitions, so a one-month partition keeps a month.

Reference: [Choosing the key and the interval](best_practices.md#choosing-the-key-and-the-interval),
[create_partition](mysql_partman.md#create_partition).

## Queries

### Is my query pruning partitions?

Run `EXPLAIN` and read the `partitions` column. Compare the control column directly with constants. A function
around the column defeats pruning.

```sql
EXPLAIN SELECT COUNT(*) FROM app.events
 WHERE created_at >= '2026-11-10' AND created_at < '2026-11-11';
```

Expected: `partitions` lists one partition, such as `p20261110`. If it lists every partition, the predicate cannot
prune. A condition with only a lower bound includes every later partition, `pmax` too. Do not write
`DATE(created_at) = '2026-11-10'`; write the range as above.

Reference: [best_practices.md](best_practices.md#when-partitioning-pays-off).

### Why is a query slower after partitioning?

A query that cannot prune probes every partition, which costs more than one big table. A lookup by `id` alone
on a table partitioned by `created_at` has this problem: `id` is not the partition key. Add the control
column to the predicate, or do not partition that table.

Reference: [best_practices.md](best_practices.md#when-partitioning-pays-off).

## Time

### Which time zone do the partitions use?

The control column decides.

- `DATE` and `DATETIME`: the bounds are plain values with no zone. By default "now" is `NOW()` in the session of
  the caller: the event runs in the time zone stored with the event (the session zone when it was created), a
  manual call or a cron session in theirs, and the same instant can give different partitions. If maintenance
  runs from sessions with different zones, create the table with the option `time_zone`
  (`'{"time_zone": "+00:00"}'`, since 1.2.0): it is saved in `part_config.time_zone` and maintenance uses it
  whoever calls, as for `TIMESTAMP`. Without the option (NULL) the behaviour is the one above, so keep the sessions
  the same. The option is not accepted for `TIMESTAMP` tables.
- `TIMESTAMP`: stored as `RANGE (UNIX_TIMESTAMP(col))` with integer bounds. The zone at `create_partition` is
  saved in `part_config.time_zone`; maintenance switches the session to it and back. Do not change it after
  partitions exist.
- Integer epoch columns and UUIDv7: always UTC.

```sql
SELECT table_schema, table_name, control_type, partition_method, time_zone FROM partman.part_config;
```

Named zones (`'America/Sao_Paulo'`) need the time zone tables; fixed offsets (`'-03:00'`) do not.

Reference: [TIMESTAMP columns and time zones](mysql_partman.md#timestamp-columns-and-time-zones).

### Should I use DATETIME or TIMESTAMP for the control column?

`DATETIME` with `RANGE COLUMNS` has readable bounds and prunes on plain comparisons. `TIMESTAMP` works through
`UNIX_TIMESTAMP`, with integer bounds that belong to one zone. Pick `DATETIME` for new tables unless you need
`TIMESTAMP` semantics. `UNIX_TIMESTAMP` is 0 outside 1970-01-01 to 3001-01-18 on 8.0.28 and later, and a bound
there is refused.

Reference: [Supported control columns](mysql_partman.md#supported-control-columns),
[best_practices.md](best_practices.md#choosing-the-key-and-the-interval).

### My partition bounds look shifted by some hours.

On a `TIMESTAMP` table the bounds are local midnights of `part_config.time_zone`, stored as UTC integers. With
`'-03:00'` the bound of `p20261110` is `2026-11-11 03:00:00` UTC. The `partitions` view shows them converted
back to the table's zone. If the stored zone is wrong, the partitions must be rebuilt; changing `time_zone`
alone moves nothing.

Reference: [TIMESTAMP columns and time zones](mysql_partman.md#timestamp-columns-and-time-zones).

## Retention

### Should retention be DROP or DELETE?

Partition retention is `DROP PARTITION`. It removes the partition and its file; it writes no undo, no redo for
the rows, no row events to the binary log and leaves no fragmentation. A batched `DELETE` of the same rows does
all of those, and replicas lag behind it. `retention_keep_table = 1` (the default) first moves the partition
into a plain table with `EXCHANGE PARTITION`; set `0` to drop the data. Check the plan before the first run:

```sql
UPDATE partman.part_config SET retention = '90 day' WHERE table_schema = 'app' AND table_name = 'events';
CALL partman.run_maintenance_table('app.events', NULL, 1);   -- dry run: shows the statements
```

Reference: [Retention](mysql_partman.md#retention), [best_practices.md](best_practices.md#retention-drop-or-exchange-then-drop).

### Which partitions does retention remove?

Those whose upper bound is at or below `NOW() - retention` (time tables; UTC for epoch tables), or at or below
`MAX(control) - retention` (id tables). The last partition before `pmax` is never removed, so the newest
partition survives even with a short retention. An empty id table expires nothing.

Reference: [Retention](mysql_partman.md#retention).

### Where do archived partitions go, and how do I get rid of them?

With `retention_keep_table = 1` each expired partition becomes a plain table `<table>_<partition>` (a long name is
shortened to 64 characters with a hash) in `retention_schema`, or in the schema of the table. Nothing drops
them. Export them, then drop the table by hand. An archive table that holds rows is never overwritten: retention
logs an `error` and keeps the partition.

```sql
SELECT TABLE_NAME, TABLE_ROWS FROM information_schema.TABLES
 WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME LIKE 'events\_p%';
```

Reference: [Retention](mysql_partman.md#retention), [managed_services.md](managed_services.md#exporting-an-archived-partition-to-s3).

### Why does retention log an alert about instant columns?

`EXCHANGE PARTITION` is refused on a table that has columns added or dropped with `ALGORITHM=INSTANT`. Maintenance
detects this (MySQL 8.0.29 and later, `INNODB_TABLES.TOTAL_ROW_VERSIONS`; it needs the `PROCESS` privilege), logs an
`alert` and skips retention for the table. Options: rebuild the table once, or set `retention_keep_table = 0`.
Check the table:

```sql
SELECT NAME, TOTAL_ROW_VERSIONS FROM information_schema.INNODB_TABLES WHERE NAME LIKE 'app/events%';
```

```sql
ALTER TABLE app.events ENGINE = InnoDB;   -- rebuild: copies the table; run it in a window
```

An online schema change tool also clears it. To avoid it later, add columns with `ALGORITHM=INPLACE`.

Reference: [Retention](mysql_partman.md#retention), [replication.md](replication.md#online-schema-change-tools).

## Locks and maintenance runs

### Why was my table skipped?

A transaction older than `long_trx_threshold` seconds (default 60) holds a metadata lock on the table. A partition
`ALTER` would queue behind it, and every new query on the table behind the `ALTER`. The run logs a `skipped` row
that names the session and goes on. Find it:

```sql
SELECT l.logged_at, l.message
  FROM partman.part_log AS l
 WHERE l.status = 'skipped' ORDER BY l.id DESC LIMIT 5;
```

Finish or kill that session. `long_trx_threshold = 0` turns the check off. The check needs `performance_schema`; when
it is off the check finds nothing and the table is maintained anyway. The check runs only in the scheduled
`run_maintenance*` calls; manual drops, `partition_gap_fill` and the `*_proc` calls do not have it
([concurrency.md](concurrency.md#metadata-locks)).

Reference: [run_maintenance](mysql_partman.md#run_maintenance), [monitoring.md](monitoring.md#what-can-go-wrong),
[managed_services.md](managed_services.md#parameter-limits).

### Why do `partitions` or `status` show nothing for my table?

Both views read `information_schema` as the caller. MySQL shows a table's partitions only to an account that has
some privilege on that table. A caller without one sees no `partitions` rows for it. `status` still returns the
row, with `partitions` and `premade` at 0 and no oldest, newest or pmax estimate. Query the views as the account
that owns the tables, or as the definer.

```sql
SELECT CURRENT_USER();
SHOW GRANTS;
```

Reference: [partitions](mysql_partman.md#partitions), [status](mysql_partman.md#status).

### Which locks does maintenance take, and will it block my inserts?

`REORGANIZE PARTITION pmax` on an empty `pmax`, `ADD PARTITION` and `DROP PARTITION` need a short exclusive metadata
lock on the table. They wait for open transactions that touched it, for at most `lock_wait_timeout` seconds
(default 5, set for the session), retry `lock_retries` times and then log an `error`. With no long transactions
the lock is held for milliseconds. Scheduled maintenance never starts a table copy.

Reference: [architecture.md](architecture.md#which-ddl-is-used-and-what-it-costs),
[best_practices.md](best_practices.md#metadata-locks-are-the-real-risk).

### Why did maintenance not run?

Check in this order: the scheduler, the event, the log.

```sql
SELECT @@event_scheduler;
SELECT EVENT_NAME, STATUS, LAST_EXECUTED FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman';
SELECT table_schema, table_name, maintenance_last_run, seconds_since_last_run, last_status FROM partman.status;
```

`event_scheduler` is off in the default RDS and Aurora parameter groups. A replica shows the event as
`SLAVESIDE_DISABLED`; that is normal. A server that is read-only logs one `skipped` row and does nothing.
`maintenance_last_run` is `NULL` for a table that never ran and for one whose last run failed; read the `error`
rows of `partman.part_log`.

The scheduler state is not a column of `partman.status`; the check is the `SELECT @@event_scheduler` above. The
`DATETIME` control column and the session `time_zone` are covered in
[Which time zone do the partitions use?](#which-time-zone-do-the-partitions-use).

Reference: [Scheduling](mysql_partman.md#scheduling), [monitoring.md](monitoring.md),
[managed_services.md](managed_services.md#the-event-scheduler).

### How do I run maintenance by hand, or stop it for one table?

```sql
CALL partman.run_maintenance_table('app.events', NULL, 1);   -- dry run, shows the statements
CALL partman.run_maintenance_table('app.events', NULL, 0);   -- real run, even when automatic_maintenance = 0
UPDATE partman.part_config SET automatic_maintenance = 0 WHERE table_schema = 'app' AND table_name = 'events';
```

Reference: [run_maintenance_table](mysql_partman.md#run_maintenance_table).

### How do I stop managing a table?

`config_cleanup` removes the table's `part_config` row. The table, its partitions and its data are left as they
are, and `part_log` rows stay. It can be adopted again.

```sql
CALL partman.config_cleanup('app.events');
```

Reference: [config_cleanup](mysql_partman.md#config_cleanup).

## pg_partman, upgrades and other servers

### How does it differ from pg_partman?

The main differences: partitions are part of one table, not child tables, so there is no template table and no
privilege or index inheritance. `pmax` replaces the default partition and must stay empty. Retention exchanges a
partition into a plain table instead of detaching it. Every DDL commits by itself, so each statement is logged
and a run can resume. The scheduler is an event, not a background worker. Maintenance is a procedure, never a
function. Procedures take positional arguments; `NULL` means default and options are a JSON object. Several
pg_partman features have no MySQL equivalent and are not planned (see [parity.md](parity.md)); HASH and KEY subpartitions exist since 0.7.0.

Reference: [scope.md](scope.md#mysql-is-not-postgresql-what-changes), [Parity matrix](scope.md#parity-matrix).

### Is it safe on replicas and on managed services?

Partition DDL replicates as statements. Run maintenance on the primary only. The event is disabled on replicas and
`run_maintenance()` returns at once on a read-only server. After a failover enable the event on the new primary,
or schedule from outside. On RDS, Aurora, Cloud SQL and Azure no `SUPER` is needed, but with the binary log on the install needs
`log_bin_trust_function_creators = 1` (a parameter group setting there), or it fails with error 1419.

Reference: [replication.md](replication.md), [managed_services.md](managed_services.md).

### How do I upgrade?

Apply the update scripts for each release step that changes a table, in order, then the install file of the new
version. The install file refuses to run on an old `part_config` layout and says which script to apply. From
0.4.0:

```bash
mysql -u root -p < updates/mysql_partman--0.4.0--0.5.0.sql
mysql -u root -p < updates/mysql_partman--0.5.0--0.6.0.sql
mysql -u root -p < updates/mysql_partman--0.6.0--0.7.0.sql
mysql -u root -p < updates/mysql_partman--0.7.0--0.8.0.sql
mysql -u root -p < updates/mysql_partman--0.8.0--0.9.0.sql
mysql -u root -p < updates/mysql_partman--0.9.0--1.0.0.sql
mysql -u root -p < updates/mysql_partman--1.0.0--1.1.0.sql
mysql -u root -p < updates/mysql_partman--1.1.0--1.2.0.sql
mysql -u root -p < updates/mysql_partman--1.2.0--1.3.0.sql
mysql -u root -p < dist/mysql_partman--1.3.0.sql
```

```sql
SELECT partman.version();
```

From 0.3.0 apply the 0.4.0 to 0.5.0 script (the 0.3.0 to 0.4.0 file is an empty placeholder), from 0.2.0 apply
`mysql_partman--0.2.0--0.3.0.sql` first. Tables and `part_config` rows are kept; routines and views are replaced.
The event is created only if it does not exist, so its schedule is kept. Run the files on the primary only.

Reference: [README](../README.md#install), [architecture.md](architecture.md#install-upgrade-version).

### Does it work on MariaDB?

Yes, on MariaDB 10.11 and 11.4, with the same install file. CI runs the
whole test suite on both versions. A few things differ (views and privileges, the long-transaction pre-check, generated
control columns); they are listed in [mariadb.md](mariadb.md). The main target remains MySQL 8.0.19 and later (8.0.39
is the oldest tested), 8.4 and current releases.

Reference: [mariadb.md](mariadb.md), [Compatibility](architecture.md#compatibility).
