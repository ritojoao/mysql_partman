# Replication and clusters

How mysql_partman behaves with replicas, Group Replication, InnoDB Cluster, Galera and online schema change
tools.

> **Status.** The SQL test suite runs on a single server. One test runs a source and an asynchronous GTID replica,
> [`tests/replication/run.sh`](../tests/replication/run.sh) ([testing.md](testing.md#source-and-replica-test)); claims
> it proves are marked *(tested)*. Statements marked *(code)* are read from the SQL in `sql/`. Statements marked
> *(MySQL)* follow from how MySQL replication works. Nothing on this page about Group Replication, Galera, Percona
> XtraDB Cluster or an online schema change tool has been run with mysql_partman (untested); where a step is a
> recommendation, it says so. The managed-service variants are in
> [managed_services.md](managed_services.md).

- [How partition DDL replicates](#how-partition-ddl-replicates)
- [Run maintenance on the primary only](#run-maintenance-on-the-primary-only)
- [Different layouts or retention on a replica](#different-layouts-or-retention-on-a-replica)
- [Lag from REORGANIZE and EXCHANGE](#lag-from-reorganize-and-exchange)
- [A replica that blocks the applier](#a-replica-that-blocks-the-applier)
- [Group Replication and InnoDB Cluster](#group-replication-and-innodb-cluster)
- [Galera and Percona XtraDB Cluster](#galera-and-percona-xtradb-cluster)
- [Online schema change tools](#online-schema-change-tools)

## How partition DDL replicates

Everything maintenance does to a user table is DDL, and MySQL writes DDL to the binary log as the statement
text, whatever `binlog_format` is. The statements *(code)*:

| step | statement |
|---|---|
| premake | ``ALTER TABLE `s`.`t` REORGANIZE PARTITION pmax INTO (PARTITION ..., PARTITION pmax VALUES LESS THAN (MAXVALUE))`` or, without `pmax`, `ALTER TABLE ... ADD PARTITION (...)` |
| analyze | ``ALTER TABLE `s`.`t` ANALYZE PARTITION `p```, or `ANALYZE TABLE` |
| retention, drop | ``ALTER TABLE `s`.`t` DROP PARTITION `p`, ...`` |
| retention, keep | `CREATE TABLE a LIKE t`, `ALTER TABLE a REMOVE PARTITIONING`, ``ALTER TABLE t EXCHANGE PARTITION `p` WITH TABLE a``, ``ALTER TABLE t DROP PARTITION `p` `` |

*(tested)* With `binlog_format` `ROW`, `STATEMENT` and `MIXED`, `create_parent`, a premake run, a retention drop and
`partition_data_proc` on the source leave the replica with the same partition names and bounds, the same rows per
partition and the same `CHECKSUM TABLE`.

A replica runs the same statements against its own copy of the table. That has three consequences:

- The replica must have the same partitions as the source at that moment. If `pmax` does not exist there,
  `REORGANIZE PARTITION pmax` fails (an error about the partition list) and the SQL thread stops.
- The statements are applied in binary-log order, one at a time. A DDL on a replica waits for a metadata lock
  like any statement.
- Row changes to the table replicate as usual. Rows already sit in the right partition because the replica
  partitions them with the same bounds.

The other writes of a run replicate like any table writes: `INSERT` into `partman.part_log`, `UPDATE` of
`partman.part_config.maintenance_last_run`, and the purge of old `part_log` rows. The purge is
`DELETE ... ORDER BY logged_at LIMIT 10000`; with `binlog_format = STATEMENT` MySQL flags a `LIMIT` that is
not ordered by a unique key as unsafe and writes a warning to the error log *(MySQL)*. `ROW` (the default) and
`MIXED` log it without that warning. *(tested)* The `INSERT` into `part_log` and the `UPDATE` of
`maintenance_last_run` arrive: the row counts of `part_config` and `part_log` and `maintenance_last_run` are equal on
both servers after each step. The warning itself is not asserted (the test prints the count of such lines in the
source log under `STATEMENT`).

The install file and the update scripts are DDL and DML too. Run them on the primary only; the replicas
receive the routines, views and tables through replication. *(tested)* Installed on the source only, the schema
`partman` with all its tables and routines and the event reach the replica.

### The event on replicas

The event `partman.run_maintenance_event` reaches a replica through replication. A replica stores events it
receives as disabled: `STATUS` is `SLAVESIDE_DISABLED`, called `REPLICA_SIDE_DISABLED` since MySQL 8.2.
That is expected; the DDL arrives through the binary log instead. *(tested)* With the event scheduler `ON` on the
replica, the event there is in one of those two states and has no `LAST_EXECUTED`. Look at it:

```sql
SELECT EVENT_NAME, STATUS, LAST_EXECUTED
  FROM information_schema.EVENTS
 WHERE EVENT_SCHEMA = 'partman';
```

The event is created with `CREATE EVENT IF NOT EXISTS` *(code)*, so a replica that already had it keeps its
status when the install file is applied again.

## Run maintenance on the primary only

- Schedule the event, or the external job, on the primary. After a promotion, enable the event on the new
  primary:

  ```sql
  ALTER EVENT partman.run_maintenance_event ENABLE;
  ```

- `run_maintenance()` returns at once, logging a `skipped` row, while `@@GLOBAL.read_only`,
  `@@GLOBAL.super_read_only` or `@@GLOBAL.innodb_read_only` is 1, or the server is a Group Replication member that
  is not PRIMARY, and the setting `skip_read_only` is `on` *(code)*. A cron job that points at
  every node is therefore safe if every replica is read-only. A replica that is not read-only is not
  protected. Under `super_read_only` (MySQL) not even the `skipped` row can be written, so the call returns with no
  row at all; on MariaDB, where `read_only` does not stop an account with `SUPER`, the row is written on the replica
  itself (and not replicated back). *(tested)* `run_maintenance()` on a read-only replica does not raise and changes
  nothing in the data, the layout or `part_config`, and logs or does not log the `skipped` row as just described.
- Do not set `skip_read_only` to `off` on a replica. The run would try DDL that the source also runs, and the
  two would collide.
- The lock `GET_LOCK('partman.maintenance')` is local to one server *(code)*. It stops two runs on one server.
  It does not stop a run on the old primary and one on the new primary after a failover; the read-only check
  does.
- A demoted primary that is not yet read-only still has its event enabled. Make it read-only first
  (`SET GLOBAL super_read_only = ON` by an administrator) when you demote it by hand.

## Different layouts or retention on a replica

mysql_partman does not support a replica whose partitions differ from the source. The DDL replicates as
statements and assumes the same layout on both sides.

`sql_log_bin = 0` is not an answer: changing it needs `SUPER` or `SYSTEM_VARIABLES_ADMIN`, which managed
services do not give, and mysql_partman never sets it. Running partition DDL on a replica behind the source's
back does not work either: the next replicated `REORGANIZE` or `DROP PARTITION` meets a layout it does not
expect.

What to do instead:

- **Same layout, longer or shorter history on a replica**: not possible with DDL replication. Keep the same
  retention everywhere. For a longer history, set `retention_keep_table = 1` on the source and export the
  archive tables before dropping them ([managed_services.md](managed_services.md#exporting-an-archived-partition-to-s3));
  for a copy that keeps everything, use a separate instance filled by a dump or by CDC from the source, not a
  replica.
- **A replica that must own its layout** (a reporting copy with its own retention): MySQL replication filters
  work per table or per database. They drop the DDL and the rows of a table together; there is no filter that
  drops only the DDL. So the table cannot be both replicated and laid out differently. Recommendation, not
  tested: feed such a copy by another path (a dump plus a CDC tool) into an independent database, and install
  mysql_partman there as on any primary, with its own `part_config`.
- On RDS, Aurora, Cloud SQL and Azure replication filters are set with provider tools (parameter group or
  stored procedures such as `mysql.rds_set_...`), not `CHANGE REPLICATION FILTER` *(provider)*.

A replica that runs its own maintenance also needs a writable session: `skip_read_only` would have to be `off`,
and a `read_only` server refuses writes from accounts without `CONNECTION_ADMIN` or `SUPER` while
`super_read_only` refuses everyone *(MySQL)*.

## Lag from REORGANIZE and EXCHANGE

- **Premake**: `REORGANIZE PARTITION pmax INTO (...)` with an empty `pmax` is a metadata change; replicas apply it
  as fast as the source did *(code, architecture.md)*.
- **Rows in `pmax`**: a `REORGANIZE` of a non-empty `pmax` copies the rows. The statement is written to the
  binary log when it commits, so the replica starts after the source has finished, and then copies the same rows
  on its own, one statement on one applier thread. Lag grows by about the source's duration, at least.
  Parallel replica workers do not split one DDL. `pmax_repair_max_rows` (default 100000) caps what maintenance
  repairs by itself; above it nothing is reorganized *(code)*. Keep it small on replicated tables. Look for
  rows first:

  ```sql
  CALL partman.check_default(1);
  ```

- **`partition_gap_fill`** also reorganizes non-empty partitions. It has a dry-run argument
  (`CALL partman.partition_gap_fill('app.events', 1)`); run the real one in a quiet period and watch the lag.
- **Retention with `retention_keep_table = 1`**: `CREATE TABLE ... LIKE` and `REMOVE PARTITIONING` run on an
  empty table. `EXCHANGE PARTITION` swaps the partition with the empty archive table, which is a metadata
  change plus a check of the rows in the table that goes into the partition (none). `DROP PARTITION` then
  drops the emptied partition. On a replica the same four statements run in order. The rows were already
  there, so the replica's `EXCHANGE` moves them in the same instant way.
- **Retention with `retention_keep_table = 0`**: `DROP PARTITION` of a big partition removes its tablespace
  file. The cost of that depends on the file system and the size; check the lag on a replica the first time
  with a partition of production size.
- `max_partitions_per_run` (default 100) limits how many partitions one `REORGANIZE` creates, which also
  limits the size of the statement the replica must apply.

Watch lag with `SHOW REPLICA STATUS` (`Seconds_Behind_Source`) or, in 8.0, with
`performance_schema.replication_applier_status_by_worker`.

## A replica that blocks the applier

A long query or an open transaction on a replica holds a metadata lock on a partitioned table. The replicated
`ALTER TABLE` waits for it, and every event behind it waits too. The waits use the replica's own
`lock_wait_timeout` (global, one year by default), not the `part_config.lock_wait_timeout` of the source
*(MySQL)*. To see who blocks:

```sql
SELECT * FROM sys.schema_table_lock_waits;
```

Kill the blocking session, or move long reports to a replica that does not feed others. On the source,
`long_trx_threshold` makes maintenance skip a table while a long transaction holds a lock there *(code)*; it
looks at the server where it runs, not at the replicas.

## Group Replication and InnoDB Cluster

**Single-primary mode** (the default for InnoDB Cluster):

- Secondaries run with `super_read_only = ON`. `run_maintenance()` sees that and returns with a `skipped` row
  *(code)*. After a primary change the new primary is writable and the old one read-only, so the read-only check
  follows the primary by itself.
- The event on a secondary exists but is disabled, as on any replica. After a primary change the new primary's
  copy of the event is still disabled until you enable it (this is a recommendation, not tested):

  ```sql
  ALTER EVENT partman.run_maintenance_event ENABLE;
  ```

  The simplest setup is an external scheduler that connects through MySQL Router's read-write port. Then no
  event has to be enabled anywhere, and the call goes to the primary of the moment.
- Since 0.6.0 the run also reads this server's `MEMBER_ROLE` in `performance_schema.replication_group_members`
  and, while `skip_read_only` is `on`, skips with a `skipped` row when it is not `PRIMARY`. With no row (not a
  member), an empty table or no privilege on it, nothing changes. The decision is covered by a test; the read
  of the table on a live cluster is not tested. In multi-primary mode every member is PRIMARY: schedule one.

To find out from SQL whether this member is the primary (single-primary mode):

```sql
SELECT @@group_replication_single_primary_mode AS single_primary;

SELECT MEMBER_HOST, MEMBER_ROLE, MEMBER_STATE
  FROM performance_schema.replication_group_members
 WHERE MEMBER_ID = @@server_uuid;
```

Expected on the primary: `single_primary = 1`, `MEMBER_ROLE = PRIMARY`, `MEMBER_STATE = ONLINE`. A cron
wrapper can run `CALL partman.run_maintenance()` only when the second query returns `PRIMARY`.

**Multi-primary mode**:

- Every member is writable. The read-only check does nothing, and `GET_LOCK` is per member, so two members could
  run maintenance at once.
- MySQL documents that DDL and DML on the same object issued concurrently on different members are not
  supported in multi-primary mode *(MySQL)*. Partition DDL on a table that other members are writing is exactly
  that.
- Run maintenance from one member only: enable the event on one member, or use an external scheduler
  that always connects to the same one. After that member fails, move the job by hand.
- Prefer single-primary mode for partitioned tables.

General group requirements apply: InnoDB tables with a primary key. A partitioned table managed by
mysql_partman always has a primary key that includes the control column.

A secondary that is slow to apply a DDL (a long query holds a lock there) pushes back through flow control and
slows writes on the whole group. See [A replica that blocks the applier](#a-replica-that-blocks-the-applier).

## Galera and Percona XtraDB Cluster

Not tested, and MariaDB is not a supported target yet. Notes from how Galera works *(recommendations)*:

- DDL replicates with Total Order Isolation (`wsrep_OSU_method = TOI`, the default). The statement runs on every
  node at the same point in the order, and no write set is applied while it runs. A metadata-only
  `REORGANIZE` with an empty `pmax` is short. A `REORGANIZE` of a non-empty `pmax`, a `partition_gap_fill`, or
  a `DROP PARTITION` of a huge partition stalls the whole cluster for as long as it takes. Keep `pmax` empty
  and keep `pmax_repair_max_rows` low.
- Transactions on other nodes that touch the table can be aborted when the DDL arrives (deadlock error to the
  client). Applications should retry.
- Do not use `wsrep_OSU_method = RSU` for partition changes: the layout would then differ per node.
- Events are replicated as DDL and run on every node. `GET_LOCK` is local to a node *(code)*. Two nodes would
  run the same `REORGANIZE`; the second finds the partitions already there and logs an `error` row. Enable the
  scheduler on one node only (`event_scheduler = OFF` in the configuration of the others), or use an external
  scheduler pointed at one node or a virtual IP, with a failover of that job.
- Galera nodes are not read-only, so `skip_read_only` does not help.
- Percona XtraDB Cluster has `pxc_strict_mode`. In `ENFORCING` mode it refuses some statements. Check that
  `GET_LOCK` is accepted on your version before you rely on the install; run the first dry run:

  ```sql
  CALL partman.run_maintenance_table('app.events', NULL, 1);
  ```

## Online schema change tools

gh-ost, pt-online-schema-change and Spirit change a table by building a shadow copy, copying rows, keeping it in
step with the original, and swapping the names. They are the tools for two jobs: converting a big live table to
a partitioned one (see the [how-to](mysql_partman_howto.md#partitioning-an-existing-table)), and changing a
table that partman already manages (adding a column, changing an index).

For a table that partman manages, the shadow table is built from the original's definition. That includes its
partitions *(verify with your tool and version)*. The partitions are then fixed at that moment while partman
keeps changing the original. Two things go wrong:

- **New partitions are missing on the shadow table.** Rows inserted after the start for a period that has no
  partition on the shadow land in its `pmax`. After the swap the table has rows in `pmax`.
- **Retention runs on the original only.** A partition dropped or archived there after the copy began stays in
  the shadow table with its rows. After the swap they are back.

So during the migration stop partman from touching the table, and make sure the layout covers the migration:

```sql
-- before: enough premake for the migration time, then stop the automatic runs
UPDATE partman.part_config SET premake = 30 WHERE table_schema = 'app' AND table_name = 'events';
CALL partman.run_maintenance_table('app.events', NULL, 0);
UPDATE partman.part_config SET automatic_maintenance = 0 WHERE table_schema = 'app' AND table_name = 'events';
```

Run the tool. Then:

```sql
-- after the swap: put the table back under maintenance
UPDATE partman.part_config SET premake = 4, automatic_maintenance = 1
 WHERE table_schema = 'app' AND table_name = 'events';
CALL partman.check_default(1);
CALL partman.run_maintenance_table('app.events', NULL, 1);   -- dry run: read the plan
CALL partman.run_maintenance_table('app.events', NULL, 0);
```

Notes:

- `premake` must cover the whole migration (`migration time / interval`, plus a margin).
  `max_partitions_per_run` (default 100) limits one run; raise it for the call if you need more.
- The names do not change with the swap, so `part_config` stays valid. If the tool changes the control column,
  the primary key or the `PARTITION BY` clause, `part_config` must follow: see
  [Partitioning an existing table](mysql_partman_howto.md#partitioning-an-existing-table) and
  `dump_partitioned_table_definition`.
- If the alter is only `ADD COLUMN`, `ALGORITHM=INSTANT` is much cheaper than a copy but blocks
  `EXCHANGE PARTITION` (retention with `retention_keep_table = 1` is then refused with an `alert`). A copy by one
  of these tools rebuilds the table and clears that. See [faq.md](faq.md#why-does-retention-log-an-alert-about-instant-columns).
- The swap is a `RENAME TABLE` that needs a metadata lock. A partman run holding or waiting for a lock on the
  same table can delay the cut-over, which is one more reason to keep `automatic_maintenance = 0` until the tool
  is done.
- On replicas the tools work the usual way: run on the primary, or use the tool's replica mode. The swap
  replicates as a rename; the shadow table's partitions came with its definition.
- Foreign keys are not supported on partitioned tables ([faq.md](faq.md)), so the tools' foreign key handling
  does not apply to these tables.
- Triggers made by pt-online-schema-change, and the binlog reader of gh-ost and Spirit, work as on any table.
  mysql_partman adds no triggers.
