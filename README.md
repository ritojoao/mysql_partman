# mysql_partman

Partition management for MySQL, in the spirit of PostgreSQL's
[pg_partman](https://github.com/pgpartman/pg_partman).

Status: design phase, nothing usable yet.

## Why

MySQL has native partitioning but no maintained tool to run it day to day.
The usual answer is a stored procedure and an EVENT copied from a blog post.
The closest project, yahoo/mysql_partition_manager, was archived in 2020.

## MVP scope

- `partman` schema with a `part_config` table, one row per managed table.
- `create_parent()` for RANGE COLUMNS by date/datetime and by integer id.
- Premake: keep N future partitions ahead of the data.
- `run_maintenance()`, callable from the event scheduler or an external cron.
- Retention: DROP old partitions, or EXCHANGE them into an archive table.
- Keep the MAXVALUE catch-all partition empty, and alert and repair when rows land in it.
- Maintenance log table and a dry-run mode.
- Short `lock_wait_timeout` with retry around every ALTER.
- Test matrix: MySQL 8.0, 8.4, 9.7 and MariaDB.

## Later

- Partition an existing table in batches (via gh-ost or pt-online-schema-change).
- HASH subpartitions, LIST partitions.
- `undo_partition()`.
- Prometheus metrics.
- Run only on the primary in a replication topology.

## MySQL constraints the design works around

- RANGE has no DEFAULT partition. `REORGANIZE PARTITION` on MAXVALUE rewrites its rows, so MAXVALUE must stay empty.
- Every unique key must include the partitioning column.
- Partitioned tables cannot have foreign keys.
- Partition ALTERs take a metadata lock.
- At most 8192 partitions per table.
- `event_scheduler` is off by default.
