# MySQL partitioning practices behind the design

Why mysql_partman behaves the way it does, and what to keep in mind when
partitioning tables in MySQL. Each point names where the tool applies it.

## When partitioning pays off

Partitioning in MySQL is mainly a **data lifecycle** tool. It is worth it when:

- old data is removed in bulk. `DROP PARTITION` is a metadata operation; a
  `DELETE` of the same rows generates undo, redo, binlog and replication lag, and
  leaves fragmentation behind;
- nearly every query filters on the partition column, so pruning applies;
- a table is large enough that index maintenance on the hot part should stay in
  memory while the cold part does not.

It does not make point lookups faster, and queries that cannot prune get slower
because every partition is probed. Aim for tens to a few hundred partitions.
Thousands work, but opening a table and planning get slower as the count grows,
and the hard limit is 8192 including subpartitions.

mysql_partman: `status.partitions_left`, the `max_partitions_per_run` guard, and
retention to keep the count bounded.

## Choosing the key and the interval

- Partition on the column used for retention, almost always the creation time or
  a monotonically increasing id.
- Every PRIMARY and UNIQUE key must contain the partition column. A table with
  `PRIMARY KEY (id)` becomes `PRIMARY KEY (id, created_at)`. `id` stays unique in
  practice when it is AUTO_INCREMENT, but the database no longer enforces it;
  `check_unique` verifies it.
- Foreign keys are not supported on partitioned tables in either direction.
- Pick the interval so that one partition is the unit you drop or archive, and so
  that the active partition's indexes fit in the buffer pool. Daily or monthly is
  right for most tables. Hourly only for very high volume with short retention.
- Prefer `DATETIME` or `DATE` with `RANGE COLUMNS`. Bounds are readable and
  pruning works on plain comparisons.
- `TIMESTAMP` cannot be used with `RANGE COLUMNS`. The only supported form is
  `RANGE (UNIX_TIMESTAMP(col))`, with integer bounds. It prunes correctly and is
  time zone independent, which is an advantage; the bounds are just less readable.
- Legacy `RANGE (TO_DAYS(col))` always scans the first partition as well when
  pruning a range, because invalid dates evaluate to NULL and sort first. Keep the
  first partition small or empty on such tables, or migrate to `RANGE COLUMNS`.
- Do not change `sql_mode` after partitioning; expression results can change and
  rows end up in the wrong partition. mysql_partman does not record or check
  `sql_mode`; note it yourself when you register a table.

## Keep the catch-all empty

`REORGANIZE PARTITION` copies the rows of the partitions it reorganizes and holds
a lock that blocks writes while it does. On an empty partition there is nothing to
copy, so it is effectively instant. The whole premake strategy rests on this:

- always have a `MAXVALUE` partition so inserts cannot fail;
- always split it **before** data reaches it;
- run maintenance at least twice per interval and keep `premake` large enough to
  survive a weekend without the scheduler.

Without a catch-all, `ADD PARTITION` is equally cheap but an insert beyond the
last partition fails with error 1526. Choose that only when a failed insert is
better than a row in the wrong place.

mysql_partman: `premake` (default 4), `check_default`, `alert` rows in the log,
`pmax_repair_max_rows`.

## Know what each DDL costs

InnoDB, MySQL 8.0 and 8.4:

| Statement | Concurrent DML | Copies rows |
|---|---|---|
| `ADD PARTITION` (RANGE/LIST) | yes | no |
| `DROP PARTITION` | yes | no |
| `TRUNCATE PARTITION` | yes | no |
| `EXCHANGE PARTITION` | yes | no (validates the rows unless `WITHOUT VALIDATION`, which mysql_partman does not use) |
| `REORGANIZE PARTITION` | reads only | yes, the affected partitions |
| `REBUILD`/`OPTIMIZE PARTITION` | reads only | yes; OPTIMIZE rebuilds the whole table |
| `COALESCE`/`ADD PARTITION` (HASH/KEY) | reads only | yes |
| `PARTITION BY ...`, `REMOVE PARTITIONING` | reads only | whole table |

All of them need an exclusive metadata lock for a moment at the start and end.
None is `INSTANT`.

mysql_partman: scheduled maintenance uses only the first four plus REORGANIZE of
an empty `pmax`. Anything that copies is behind an explicit call or threshold.

## Metadata locks are the real risk

An `ALTER TABLE` waits for every open transaction that touched the table. While
it waits, **every new query on that table queues behind it**. A forgotten
transaction plus a routine partition ALTER is a classic outage.

- Use a short `lock_wait_timeout` for the ALTER and retry later, rather than wait.
- Before the ALTER, look for long-running transactions holding a lock on the
  table and skip the run if there are any.
- Keep the DDL itself short, which the empty-catch-all rule guarantees.

mysql_partman: `lock_wait_timeout` 5 s, `lock_retries`, `long_trx_threshold`,
`skipped` rows in the log.

## Retention: drop, or exchange then drop

- `DROP PARTITION` when the data is not needed.
- To keep it: `EXCHANGE PARTITION` with an empty table of identical structure,
  then drop the now empty partition. The data becomes an ordinary table that can
  be dumped, moved with a transportable tablespace, or dropped later.
- EXCHANGE requires identical definitions, including row format and index set,
  and fails when the partitioned table has instantly added or dropped columns
  that the new table does not share. `CREATE TABLE ... LIKE` followed by
  `REMOVE PARTITIONING` is the reliable way to build the twin.
- Do ADD and DROP in separate statements. If one fails the other still happens,
  and the log shows exactly which.
- Never drop the newest partition, whatever the retention arithmetic says.
- Very large partitions (tens of GB and up): the unlink of the `.ibd` file runs inside
  the DDL, on the primary and again on every replica. Keep `retention_keep_table = 1`
  so the managed table only holds its lock for the exchange, and drop the archive
  table off peak. Smaller intervals give smaller files. See
  [design_large_drop.md](design_large_drop.md).

mysql_partman: `retention`, `retention_keep_table`, `retention_schema`,
`bin/dump_partition.sh`.

## Replication and high availability

- Partition DDL replicates as a statement. Run maintenance on the primary only.
- Events are replicated in a disabled state. After a failover, enable the event on
  the new primary (or schedule externally against the writer endpoint).
- A partition ALTER blocked by a long query on a replica stalls the applier.
  The same metadata lock caution applies there.
- `DROP PARTITION` costs about the same on the primary and on each replica, and far
  less than a batched `DELETE` of the same rows. This is the main reason to partition
  for retention. For very large files the unlink still stalls the applier for its
  duration; see the retention section above.

mysql_partman: read-only check at the start of every run.

## Managed services

- RDS, Aurora, Cloud SQL: no SUPER. Do not rely on `SET GLOBAL`, `SET sql_log_bin`
  or a specific DEFINER. Install as the master user.
- With the binary log on, creating a stored function without SUPER needs
  `log_bin_trust_function_creators = 1` (error 1419 otherwise). On RDS and Aurora
  it is a parameter group setting, not a `SET GLOBAL`.
- `event_scheduler` is set in the parameter group. On Aurora the event runs on
  the writer only.
- Aurora's `ALTER TABLE` partition operations follow the same rules as InnoDB.

mysql_partman: the install file runs no `SET GLOBAL` and needs no SUPER once `log_bin_trust_function_creators` is on; `build.sh --definer`.

## Statistics

Table statistics are per table, estimated from samples across partitions. After a
rollover the newest partition is empty or tiny and the optimizer can misjudge it.
`ALTER TABLE ... ANALYZE PARTITION p` on the partition that has just been filled
is cheap and keeps estimates sane. Avoid `OPTIMIZE PARTITION` on InnoDB: it
rebuilds the entire table.

mysql_partman: `analyze` setting, `run_analyze`.

## Partitioning a table that already has data

`ALTER TABLE ... PARTITION BY` copies the whole table and blocks writes for the
duration. For anything beyond a few gigabytes use one of:

- gh-ost or pt-online-schema-change with the `PARTITION BY` clause as the alter;
- spirit, for MySQL 8.0+ with resumable copy;
- a new partitioned table filled in batches, then an atomic `RENAME TABLE` swap.

Change the primary key to include the partition column in the same operation.

mysql_partman: `dump_partitioned_table_definition`, `partition_data_proc`, howto.

## Things partitioning does not support

Foreign keys, FULLTEXT indexes, SPATIAL columns and indexes, and (before any
workaround) unique keys without the partition column. `create_parent` checks all
of these before touching the table and says which one failed.

## Sources

- MySQL Reference Manual: Partitioning; Online DDL Operations; Restrictions and
  Limitations on Partitioning; Exchanging Partitions and Subpartitions with Tables.
- Rick James, "Partition Maintenance (DROP+REORG) for time series".
- Percona blog and Percona Toolkit documentation (pt-archiver,
  pt-online-schema-change; metadata locking).
- github/gh-ost, block/spirit documentation.
- letsencrypt/mariadb-sequential-partition-manager-py.
- yahoo/mysql_partition_manager.
- Vitess schema management documentation.
- pgpartman/pg_partman documentation.
