# Managed services

Running mysql_partman on Amazon RDS for MySQL, Amazon Aurora MySQL, Google Cloud SQL for MySQL and
Azure Database for MySQL Flexible Server.

> **Status: simulated, not verified on real instances.** `tests/replication/rds.sh` reproduces the RDS
> restrictions on one Docker server (binary log on, `log_bin_trust_function_creators=0`, event scheduler `OFF`,
> master user without `SUPER`) and installs and runs maintenance as that user, on MySQL and MariaDB. It does not
> cover parameter group plumbing, `rdsadmin`, Aurora storage, IAM or failover. The checklist at the end of this page
> has not yet been run against RDS, Aurora, Cloud SQL or Azure. Statements below are of two kinds:
>
> - **Code**: read from the SQL in `sql/` and `build.sh`. These are checked.
> - **Provider**: how the managed service behaves, from its documentation and from how MySQL works.
>   These are marked *(provider)* and each one is covered by a step of the checklist. Provider
>   behaviour changes between engine versions; trust the checklist result over this text.

Related pages: [replication.md](replication.md) for replicas and clusters, [monitoring.md](monitoring.md)
for alerts, [architecture.md](architecture.md#privileges) for the privileges the definer needs.

- [What mysql_partman needs](#what-mysql_partman-needs)
- [Installing without SUPER](#installing-without-super)
- [The event scheduler](#the-event-scheduler)
- [Failover, replicas and readers](#failover-replicas-and-readers)
- [Read-only servers and skip_read_only](#read-only-servers-and-skip_read_only)
- [Aurora specifics](#aurora-specifics)
- [Parameter limits](#parameter-limits)
- [Accounts, IAM and TLS](#accounts-iam-and-tls)
- [Backups, snapshots and archive tables](#backups-snapshots-and-archive-tables)
- [Exporting an archived partition to S3](#exporting-an-archived-partition-to-s3)
- [Manual verification checklist](#manual-verification-checklist)

## What mysql_partman needs

From the code:

- MySQL 8.0.19 or later (8.0.39 is the oldest tested). Aurora MySQL version 3 and later is MySQL 8.0
  compatible; Aurora MySQL version 2 (5.7) is not supported.
- No `SUPER`, no `SYSTEM_VARIABLES_ADMIN`, no `SET GLOBAL`, no `sql_log_bin` in the code. Session variables it sets:
  `lock_wait_timeout`, `group_concat_max_len`, `time_zone` (for `TIMESTAMP` tables) and
  `information_schema_stats_expiry`. None of them needs a privilege.
- One server setting must be right before the install. With the binary log on, MySQL lets only an account with
  `SUPER` create a stored function unless `log_bin_trust_function_creators = 1`; without it the install fails
  with error 1419, whatever the functions declare. The master user has no `SUPER`, so on RDS and Aurora set
  the variable in the parameter group (Cloud SQL: database flag; Azure: server parameter) before installing.
  It is only needed for the install, not for running maintenance. Procedures, views and the event have no such
  rule.
- The definer needs `ALTER`, `CREATE`, `DROP`, `SELECT`, `INSERT`, `DELETE` on the managed schemas,
  `CREATE`, `ALTER`, `DROP`, `INSERT` on archive schemas, `EVENT` on `partman`, and for the long-transaction
  check `SELECT` on `performance_schema` plus `PROCESS`. See [architecture.md](architecture.md#privileges).

With `sql_require_primary_key = ON`, the manual drops (`drop_partition_time`, `drop_partition_id`,
`drop_partition`) work. Other routines still create result temporary tables without a primary key, among them
`show_partitions`, `show_partition_info`, `show_partition_name`, `check_default`, `check_unique`,
`partition_data_proc`, `undo_partition_proc` and `export_partition`.

## Installing without SUPER

The install file has no `DEFINER` clause. Every routine, view and the event therefore gets the account that
ran the file as definer, and the default `SQL SECURITY DEFINER`.

On a managed service that account is normally the master user (`admin` on RDS and Aurora, `root` on Cloud
SQL, the administrator login on Azure):

```bash
mysql -h <endpoint> -u admin -p --ssl-mode=VERIFY_IDENTITY < dist/mysql_partman--1.3.0.sql
```

What the master user can and cannot do *(provider)*:

- It has `CREATE`, `ALTER`, `DROP`, `EVENT`, `CREATE ROUTINE`, `CREATE VIEW`, `PROCESS`, `SELECT` and the rest
  of the object privileges, with `GRANT OPTION`. That is enough to install and to run maintenance.
- It does not have `SUPER`, `FILE` or `SHUTDOWN`, and it cannot `SET GLOBAL` for most variables. Those are
  changed in the parameter group (RDS, Aurora), the database flags (Cloud SQL) or the server parameters
  (Azure).
- Whether it can create objects with another account as `DEFINER` depends on `SET_USER_ID`. Check with
  `SHOW GRANTS`. If it is missing, `--definer` for another account fails at install time.

Check your own privileges first:

```sql
SHOW GRANTS FOR CURRENT_USER();
```

### A dedicated definer

The master user as definer is simple, and it means the routines run with far more privilege than they
need. A narrower definer, created and used for the install:

```sql
CREATE USER 'partman'@'%' IDENTIFIED BY '...' REQUIRE SSL;

-- the schema itself
GRANT CREATE, ALTER, DROP, INDEX, SELECT, INSERT, UPDATE, DELETE, CREATE ROUTINE, ALTER ROUTINE,
      EXECUTE, CREATE VIEW, EVENT, CREATE TEMPORARY TABLES
   ON partman.* TO 'partman'@'%';

-- the managed schemas (repeat per schema; add the archive schema when retention_schema is used)
GRANT SELECT, INSERT, DELETE, ALTER, CREATE, DROP, INDEX, TRIGGER ON app.* TO 'partman'@'%';

-- the long-transaction check (optional; without them it is silent and the table is maintained)
GRANT PROCESS ON *.* TO 'partman'@'%';
GRANT SELECT ON performance_schema.* TO 'partman'@'%';
```

Then run the install file as `partman`. This grant list is derived from the code and has not been run on a
managed service; step 3 of the checklist does that.

If the master user holds `SET_USER_ID`, it can instead build the file with the definer written in and run it
itself:

```bash
./build.sh --definer 'partman@%'
```

`build.sh` rewrites `CREATE FUNCTION`, `CREATE PROCEDURE`, `CREATE EVENT` and `CREATE OR REPLACE VIEW`
(the latter with `SQL SECURITY DEFINER`). The committed `dist/` file is built without it. The account must
exist before the file runs.

### Re-running the install file

The tables are kept and the routines and views are replaced. The event is created with
`CREATE EVENT IF NOT EXISTS`, so an existing event keeps its schedule, status and definer. To change the
schedule use `ALTER EVENT partman.run_maintenance_event ON SCHEDULE EVERY 15 MINUTE;`. To change the
definer, drop the event and run the install file again:

```sql
DROP EVENT partman.run_maintenance_event;
```

## The event scheduler

The hourly event only runs when `event_scheduler` is `ON`. It is `OFF` in the default RDS and Aurora
parameter groups *(provider)*. Check the server:

```sql
SELECT @@event_scheduler;
```

Where to change it *(provider)*:

| service | where |
|---|---|
| RDS for MySQL | DB parameter group, `event_scheduler`, set to `ON` (dynamic) |
| Aurora MySQL | the DB cluster or DB parameter group that lists `event_scheduler`; set the same value for every instance that can become the writer |
| Cloud SQL | database flag `event_scheduler` |
| Azure Flexible Server | server parameter `event_scheduler` |

Then check that the event exists and is enabled:

```sql
SELECT EVENT_NAME, STATUS, LAST_EXECUTED
  FROM information_schema.EVENTS
 WHERE EVENT_SCHEMA = 'partman';
```

If you cannot or do not want to turn the scheduler on, call the procedure from outside. It is one
statement and needs `EXECUTE` on one procedure:

```sql
CALL partman.run_maintenance();
```

Typical callers: EventBridge Scheduler plus Lambda, Cloud Scheduler plus a Cloud Run job, an Azure Function,
or cron on a bastion. Point it at the writer endpoint. Choose a period of at most half the smallest
partition interval. Running more often is harmless.

## Failover, replicas and readers

What the code does:

- `run_maintenance()` returns at once, with one `skipped` row in `part_log`, while `@@GLOBAL.read_only`,
  `@@GLOBAL.super_read_only` or `@@GLOBAL.innodb_read_only` is 1, or the server is a Group Replication member that
  is not PRIMARY, and the setting `skip_read_only` is `on`.
- Events that arrive through replication are stored disabled (`SLAVESIDE_DISABLED`, called
  `REPLICA_SIDE_DISABLED` since MySQL 8.2). A promoted replica keeps the event disabled until you enable it.
- `GET_LOCK('partman.maintenance')` is local to one server. It stops two runs on the same server, not on two
  servers.

What to expect on managed services *(provider)*:

- Aurora and RDS Multi-AZ DB instance: the standby uses the same storage or a synchronous copy of it, so the
  event definition and its `ENABLED` status come with it. After a failover the new writer runs the event if its
  own `event_scheduler` is `ON`. Checklist step 11.
- RDS read replicas, RDS Multi-AZ DB cluster readers, Cloud SQL replicas, Azure replicas: the event arrives
  disabled and the server is read-only. Nothing runs there, which is right.
- After a promotion of such a replica the event stays `SLAVESIDE_DISABLED`. Enable it on the new primary:

  ```sql
  ALTER EVENT partman.run_maintenance_event ENABLE;
  ```

- Aurora readers: see the next section.
- An external scheduler pointed at the writer endpoint avoids all of this.

After a failover or a switchover, look at the last run:

```sql
SELECT table_schema, table_name, maintenance_last_run, seconds_since_last_run
  FROM partman.status;
```

## Read-only servers and skip_read_only

`skip_read_only` is a row in `partman.part_settings`, `on` by default:

```sql
SELECT name, value FROM partman.part_settings WHERE name = 'skip_read_only';
```

What the code tests is `@@GLOBAL.read_only = 1 OR @@GLOBAL.super_read_only = 1 OR @@GLOBAL.innodb_read_only = 1`.

On an Aurora reader, `innodb_read_only` is 1 *(provider)*. Whether `read_only` is also 1 is not recorded in
this project yet; step 9 of the checklist reads all three variables on a reader. The two cases:

- `read_only = 1` on the reader: the run logs one `skipped` row if it can (the insert is allowed to fail
  silently), changes nothing and returns. This is the wanted behaviour.
- `read_only = 0` and `innodb_read_only = 1`: the guard engages too (since 0.6.0; this path is not tested
  against a real reader). Do not schedule maintenance on readers anyway. If a cron host may be pointed at a reader by mistake, test first:

  ```bash
  ro=$(mysql -N -e "SELECT @@GLOBAL.read_only OR @@GLOBAL.super_read_only OR @@GLOBAL.innodb_read_only")
  [ "$ro" = "0" ] && mysql -e "CALL partman.run_maintenance()"
  ```

Turning `skip_read_only` off (`UPDATE partman.part_settings SET value = 'off' WHERE name = 'skip_read_only'`)
makes maintenance try to run on a read-only server. On RDS a read-only replica refuses the DDL. Leave it on.

## Aurora specifics

All of this is *(provider)* except where marked.

- **Shared storage.** Writer and readers use one cluster volume. A partition DDL runs once, on the writer.
  There is no per-reader copy of the data to reorganize. `DROP PARTITION` and the final drop after `EXCHANGE`
  return space to the cluster volume; Aurora releases it dynamically, so allow time before reading the
  `VolumeBytesUsed` metric.
- **DDL on the writer reaches readers.** A reader that holds a metadata lock on a table (a long query or an
  open transaction) can delay the DDL being applied there, or be cancelled by it. Keep long reports on a
  partitioned table short, or use a reader that is not the one serving traffic. Checklist step 10 covers the
  writer; the reader case is not covered by the test suite.
- **Fast DDL and INSTANT.** Aurora MySQL version 3 uses the MySQL 8.0 `INSTANT` algorithm; the fast DDL of
  version 2 is gone. A column added with `ALGORITHM=INSTANT` blocks `EXCHANGE PARTITION`, so retention with
  `retention_keep_table = 1` is refused with an `alert` (code). The detection reads
  `INFORMATION_SCHEMA.INNODB_TABLES.TOTAL_ROW_VERSIONS`, which exists from MySQL 8.0.29. On an Aurora
  version based on an older 8.0 release the detection is off and the `EXCHANGE` reports its own error as an
  `error` row. Check the engine version:

  ```sql
  SELECT VERSION(), @@aurora_version;
  ```

  Add columns to a partitioned table with `ALGORITHM=INPLACE` (rebuilds the table), or rebuild afterwards with
  `ALTER TABLE t ENGINE=InnoDB`.
- **Binary log off by default.** Aurora MySQL has `binlog_format = OFF` in the default cluster parameter
  group. Partition DDL then replicates to readers through storage and to nothing else. Turn the binary log on
  only if you need an external replica, DMS or a blue/green deployment; then
  [replication.md](replication.md) applies.
- **Blue/green deployments.** The green environment is a replica of blue, read-only until the switchover, and it
  needs the binary log. Partition DDL run on blue by maintenance replicates to green. Consequences:
  - Do not run maintenance on green. It is read-only, so the guard skips it.
  - The event on green is `SLAVESIDE_DISABLED`. After the switchover, check it and enable it if needed.
  - Do not create or drop partitions on green by hand: the next replicated statement on blue would fail on
    green and stop replication.
  - A `REORGANIZE` of a non-empty `pmax` or a large `EXCHANGE` on blue becomes lag on green.
  - During the switchover blue is read-only for a short time; maintenance skips and catches up on the next
    run.
- **Global Database.** Secondary clusters are read-only. Run maintenance on the primary cluster's writer only.

## Parameter limits

- `lock_wait_timeout`. Maintenance sets the session value from `part_config.lock_wait_timeout` (5 seconds by
  default) before every table and restores it afterwards. The server default is one year. A partition DDL
  that has to wait for a metadata lock waits at most that long and is retried `lock_retries` times (3), so a
  blocked table costs about `(1 + lock_retries) * lock_wait_timeout + lock_retries * lock_retry_sleep`
  seconds (26 with the defaults) before an `error` row. A replica applies the DDL with its own global value,
  not this one. Check it:

  ```sql
  SELECT @@GLOBAL.lock_wait_timeout, @@SESSION.lock_wait_timeout;
  ```

- `performance_schema`. The long-transaction check reads `performance_schema.metadata_locks` and
  `performance_schema.threads` and joins `information_schema.INNODB_TRX`. It needs the setting on and the
  instrument `wait/lock/metadata/sql/mdl` enabled. In the code, any failure of the check is swallowed and the
  table is maintained anyway. So with `performance_schema` off:
  - there is no `skipped` row for a long transaction;
  - the `ALTER` waits for the lock like any statement, new queries on that table queue behind it, and after
    `lock_wait_timeout` seconds it retries and finally logs an `error`;
  - nothing in `part_log` tells you the check did not run.

  RDS and Aurora have `performance_schema` off by default and turn it on with Performance Insights in
  automatic mode on larger instance classes; small classes (the burstable `t` families) often cannot use it
  *(provider)*. Check:

  ```sql
  SELECT @@performance_schema;
  SELECT NAME, ENABLED FROM performance_schema.setup_instruments WHERE NAME = 'wait/lock/metadata/sql/mdl';
  ```

  `performance_schema` is a static parameter: changing it needs a reboot. If it stays off, keep
  `long_trx_threshold` at its default for the day it is turned on, keep transactions short on managed tables,
  and watch `part_log` for repeated `retry` rows.
- `max_execution_time`, `wait_timeout` and proxy timeouts (RDS Proxy, Cloud SQL Auth Proxy) cut an external
  scheduler's connection, not the event. The `CALL` runs through all tables in one session; with many tables
  use `maintenance_wait` and run in the background (a Lambda needs a timeout above the run time).
- `information_schema_stats_expiry` is 86400 by default. `status.pmax_rows_estimate` can be a day old.

## Accounts, IAM and TLS

The event runs inside the server as its definer. It makes no connection, so IAM authentication and TLS do
not apply to it. They apply to the accounts you create for people and tools:

```sql
-- an external scheduler: may call one procedure and nothing else
CREATE USER 'partman_cron'@'%' IDENTIFIED BY '...' REQUIRE SSL;
GRANT EXECUTE ON PROCEDURE partman.run_maintenance TO 'partman_cron'@'%';
```

The procedure runs with the definer's privileges (`SQL SECURITY DEFINER`), so the scheduler account needs no
privilege on the managed tables. Monitoring accounts: see [monitoring.md](monitoring.md#monitoring-account).

IAM and TLS *(provider)*:

- RDS and Aurora, IAM database authentication: the account uses the plugin `AWSAuthenticationPlugin` and
  must require TLS. The token (`aws rds generate-db-auth-token`) lasts 15 minutes. Good for Lambda.

  ```sql
  CREATE USER 'partman_cron'@'%' IDENTIFIED WITH AWSAuthenticationPlugin AS 'RDS' REQUIRE SSL;
  ```

- Cloud SQL: IAM database authentication is a database flag plus an IAM user; the Auth Proxy or the
  connectors handle the token and TLS.
- Azure: Microsoft Entra authentication, with TLS required by default on Flexible Server
  (`require_secure_transport`).
- Force TLS for everything with `require_secure_transport = ON`, and verify the server certificate in
  clients (`--ssl-mode=VERIFY_IDENTITY` with the provider's CA bundle).

## Backups, snapshots and archive tables

With `retention_keep_table = 1` (the default) an expired partition becomes an ordinary InnoDB table
`<table>_<partition>`, in the same schema or in `retention_schema`. Consequences:

- It is in every snapshot, point-in-time restore and clone taken while it exists, and it is billed as
  storage. Nothing removes it. Drop it yourself after exporting it.
- `retention_keep_table = 0` drops the partition and its data. The only copy left is in backups, for as long
  as the backup retention period lasts.
- A snapshot is a copy of the whole instance, `partman` schema included. A restored copy has the same event
  and starts maintaining the restored tables on its own schedule (if its `event_scheduler` is `ON`). Mind
  that when you restore a copy next to production for a test: it will premake and apply retention there.
  `UPDATE partman.part_config SET automatic_maintenance = 0` on the copy, or leave the scheduler off, if you
  do not want that.
- After a restore to a point before a retention run, the archive table is not there and the partition is.
  The next run repeats the retention. After a restore to a point after it, the partition is gone and the
  archive table is there.
- An archive table that holds rows is never overwritten by retention. An interrupted run is resumed on the
  next one (see [mysql_partman.md](mysql_partman.md#retention)).

List what is waiting to be exported or dropped (archive tables of `app.events`, in the same schema):

```sql
SELECT TABLE_NAME, TABLE_ROWS, DATA_LENGTH + INDEX_LENGTH AS bytes
  FROM information_schema.TABLES
 WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME LIKE 'events\_p%'
 ORDER BY TABLE_NAME;
```

Review that list: the pattern also matches a table you created by hand.

## Exporting an archived partition to S3

First find the archive table (`<table>_<partition>`; a name longer than 64 characters is shortened, see
[mysql_partman.md](mysql_partman.md#retention)). Count its rows, export, compare, then drop.

```sql
SELECT COUNT(*) FROM app.events_p20260101;
```

**Aurora MySQL**: `SELECT ... INTO OUTFILE S3`. It needs an IAM role with write access to the bucket, attached
to the cluster, named in the cluster parameter `aws_default_s3_role`, and the privilege `SELECT INTO S3`
for the account *(provider)*:

```sql
GRANT SELECT INTO S3 ON *.* TO 'partman_export'@'%';
```

```sql
SELECT * FROM app.events_p20260101
  INTO OUTFILE S3 's3-eu-west-1://my-bucket/archive/app/events/p20260101'
  FORMAT CSV HEADER
  FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
  LINES TERMINATED BY '\n'
  OVERWRITE ON;
```

**RDS for MySQL** has no `INTO OUTFILE S3` *(provider)*. Two ways:

- Export the table from a snapshot to S3 (Parquet) with the console or
  `aws rds start-export-task --export-only <database>.<table>` (identifiers as in the provider docs). The
  task works on a snapshot, not on the live instance.
- Dump with a client and copy:

  ```bash
  mysqldump -h <endpoint> -u partman_export -p --ssl-mode=VERIFY_IDENTITY --single-transaction \
    --no-create-db app events_p20260101 | gzip > events_p20260101.sql.gz
  aws s3 cp events_p20260101.sql.gz s3://my-bucket/archive/app/events/
  ```

  MySQL Shell's `util.dumpTables('app', ['events_p20260101'], '/path')` writes a parallel, compressed dump
  of the same table.

**Cloud SQL** and **Azure**: use `mysqldump` or MySQL Shell as above, and `gsutil cp` or `az storage blob
upload`. Cloud SQL also exports a database or a query to Cloud Storage from the console and `gcloud sql export
csv`.

Only after the object is in the bucket and its size and row count match:

```sql
DROP TABLE app.events_p20260101;
```

For a plain dump, `bin/dump_partition.sh` dumps the archive table with `mysqldump`, verifies the dump and drops the
table only with `--drop`; see [Scripts in the reference](mysql_partman.md#scripts).

For the three tiers (hot, warm, cold), the `export_*` settings, the manifest, Parquet and the restore, see
[tiered_storage.md](tiered_storage.md). To bring an exported partition back, `partman.restore_partition` loads it with
`LOAD DATA FROM S3 PREFIX` on Aurora MySQL; that statement was only checked as text with `dry_run` and never run
against Aurora ([tiered_storage.md](tiered_storage.md#restore)).

## Manual verification checklist

**This checklist has not been run against a real RDS, Aurora, Cloud SQL or Azure instance.** Run it
on a scratch instance of each service before a release, from a client with TLS. Record the engine
version and the result of every step. A step that does not give the expected result is a bug in this page
or in the code; open an issue with the output. The restrictions part (binary log on, `log_bin_trust_function_creators = 0`,
scheduler off, a master user without SUPER) is already exercised by `tests/replication/rds.sh`; what only a real instance
can show is the provider plumbing.

Use a scratch schema `mpm_check` and the account that will install. Replace `<region>`, bucket and role
names.

1. **Engine version and privileges.**

   ```sql
   SELECT VERSION();
   SELECT @@aurora_version;          -- Aurora only; an error elsewhere is fine
   SHOW GRANTS FOR CURRENT_USER();
   ```

   Expected: 8.0.19 or later. Write down whether `SET_USER_ID` and `EVENT` are in the grants, and whether
   `SUPER` is absent.

2. **Install as the master user.**

   ```bash
   mysql -h <endpoint> -u admin -p --ssl-mode=VERIFY_IDENTITY < dist/mysql_partman--1.3.0.sql
   ```

   ```sql
   SELECT partman.version();
   SELECT @@log_bin_trust_function_creators, @@log_bin;
   ```

   Expected: with `log_bin_trust_function_creators = 1` the file runs with no error, also when `log_bin = 1`; with
   `log_bin_trust_function_creators = 0` and `log_bin = 1` it stops with error 1419 (write down which of the two
   your service has);
   `version()` returns `1.3.0`.

3. **Install as a dedicated definer.** On a second scratch instance (or after `DROP DATABASE partman;`)
   create `partman` with the grants of [A dedicated definer](#a-dedicated-definer) and run the file as that
   account.

   Expected: no error. If a statement is refused, add the missing privilege to the grant list on this page.

4. **Definer and security type.**

   ```sql
   SELECT DEFINER, SECURITY_TYPE, COUNT(*) AS routines
     FROM information_schema.ROUTINES
    WHERE ROUTINE_SCHEMA = 'partman'
    GROUP BY DEFINER, SECURITY_TYPE;

   SELECT DEFINER, SECURITY_TYPE, TABLE_NAME
     FROM information_schema.VIEWS
    WHERE TABLE_SCHEMA = 'partman';

   SELECT DEFINER, STATUS, INTERVAL_VALUE, INTERVAL_FIELD
     FROM information_schema.EVENTS
    WHERE EVENT_SCHEMA = 'partman';
   ```

   Expected: one row for the installing account with `SECURITY_TYPE = DEFINER`; two views, `partitions` and
   `status`, `DEFINER` security; one event with the same definer, `INTERVAL_VALUE = 1`,
   `INTERVAL_FIELD = HOUR`.

5. **Event scheduler.** Set `event_scheduler = ON` in the parameter group (or flag) and apply it.

   ```sql
   SELECT @@event_scheduler;
   SELECT STATUS FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman';
   ```

   Expected: `ON` and `ENABLED`.

6. **Create a table and register it.**

   ```sql
   CREATE DATABASE IF NOT EXISTS mpm_check;
   CREATE TABLE mpm_check.events (
     id BIGINT NOT NULL AUTO_INCREMENT,
     created_at DATETIME NOT NULL,
     payload VARCHAR(100),
     PRIMARY KEY (id, created_at)
   );
   CALL partman.create_parent('mpm_check.events', 'created_at', 'time', '1 day', 4);
   SELECT `partitions`, premade, premake, partitions_left
     FROM partman.status WHERE table_name = 'events';
   ```

   Expected: `partitions = 6` (today, four ahead, `pmax`) or the count the reference gives for the day,
   `premade = 4`, `premake = 4`, `partitions_left = 8186`.

7. **Dry run, then a real run.**

   ```sql
   UPDATE partman.part_config SET premake = 6 WHERE table_name = 'events';
   CALL partman.run_maintenance_table('mpm_check.events', NULL, 1);
   CALL partman.run_maintenance_table('mpm_check.events', NULL, 0);
   SELECT action, status, message FROM partman.part_log ORDER BY id DESC LIMIT 3;
   SELECT `partitions`, premade FROM partman.status WHERE table_name = 'events';
   ```

   Expected: the dry run returns one `REORGANIZE PARTITION pmax INTO (...)` statement; the real run logs
   `premake` / `ok`; afterwards `premade = 6` and two more partitions.

8. **The event fires by itself.**

   ```sql
   ALTER EVENT partman.run_maintenance_event ON SCHEDULE EVERY 1 MINUTE;
   UPDATE partman.part_config SET premake = 8 WHERE table_name = 'events';
   -- wait two minutes
   SELECT LAST_EXECUTED FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman';
   SELECT premade FROM partman.status WHERE table_name = 'events';
   ALTER EVENT partman.run_maintenance_event ON SCHEDULE EVERY 1 HOUR;
   ```

   Expected: `LAST_EXECUTED` is within the last minute and `premade = 8`. Put the schedule back to one hour.

9. **Read-only guard on a replica or reader.** Connect to a read replica (RDS, Cloud SQL, Azure) and to an Aurora
   reader. On each:

   ```sql
   SELECT @@GLOBAL.read_only, @@GLOBAL.super_read_only, @@GLOBAL.innodb_read_only;
   SELECT STATUS FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman';
   CALL partman.run_maintenance();
   SELECT status, message FROM partman.part_log ORDER BY id DESC LIMIT 1;
   ```

   Expected on a replica: `read_only = 1`, the event `SLAVESIDE_DISABLED` or `REPLICA_SIDE_DISABLED`, and the
   `CALL` returns without error and without DDL. The `skipped` row may be missing: the replica refuses the
   insert and the code ignores that. Expected on an Aurora reader: record the three variables. If
   `read_only = 0` the `CALL` raises an error: note it on this page and treat it as a gap in the guard.

10. **Long-transaction pre-check and `performance_schema`.**

    ```sql
    SELECT @@performance_schema;
    SELECT ENABLED FROM performance_schema.setup_instruments WHERE NAME = 'wait/lock/metadata/sql/mdl';
    ```

    In session A: `START TRANSACTION; SELECT COUNT(*) FROM mpm_check.events;` and wait longer than
    `long_trx_threshold` (set it to 5 for the test:
    `UPDATE partman.part_config SET long_trx_threshold = 5 WHERE table_name = 'events';`). In session B:

    ```sql
    CALL partman.run_maintenance_table('mpm_check.events', NULL, 0);
    SELECT status, message FROM partman.part_log ORDER BY id DESC LIMIT 1;
    ```

    Expected with `performance_schema = 1`: a `skipped` row naming session A, and no DDL. Expected with
    `performance_schema = 0`: no `skipped` row; the run waits `lock_wait_timeout` seconds, logs `retry` rows and
    finally an `error` (only if there was something to create; raise `premake` first to force it). Finish
    session A with `ROLLBACK`.

11. **Failover.** With the event enabled and the scheduler on, force a failover (Aurora: failover of the
    cluster; RDS: reboot with failover; Cloud SQL and Azure: the provider's failover command). Then:

    ```sql
    SELECT @@read_only, @@event_scheduler;
    SELECT STATUS FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman';
    ```

    Expected: on the new writer `read_only = 0`, `event_scheduler = ON`, `ENABLED`. If the status is
    `SLAVESIDE_DISABLED`, run `ALTER EVENT partman.run_maintenance_event ENABLE;`, and record that the page
    must say so for that service. Wait for the next event run and check `seconds_since_last_run` resets.

12. **Retention and the archive table.** Two tables that start five days in the past, so that old partitions
    exist. Replace `YYYY-MM-DD` with the date five days ago.

    ```sql
    CREATE TABLE mpm_check.old (
      id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, payload VARCHAR(100),
      PRIMARY KEY (id, created_at));
    CREATE TABLE mpm_check.old_instant LIKE mpm_check.old;
    CALL partman.create_partition('mpm_check.old', 'created_at', '1 day',
      '{"start_partition": "YYYY-MM-DD", "premake": 2, "retention": "1 day", "automatic_maintenance": false}');
    CALL partman.create_partition('mpm_check.old_instant', 'created_at', '1 day',
      '{"start_partition": "YYYY-MM-DD", "premake": 2, "retention": "1 day", "automatic_maintenance": false}');
    CALL partman.run_maintenance_table('mpm_check.old', NULL, 0);
    SELECT TABLE_NAME FROM information_schema.TABLES
     WHERE TABLE_SCHEMA = 'mpm_check' AND TABLE_NAME LIKE 'old\_p%';
    SELECT partition_name FROM partman.partitions WHERE table_name = 'old' ORDER BY `position`;
    ```

    Expected: one `old_p<date>` table for each partition that expired (the days before yesterday), and
    those partitions gone from `partman.partitions`; the last partition before `pmax` is still there.

13. **Instant column versus EXCHANGE** (the engine version matters). Uses `old_instant`, whose partitions have
    not been archived yet.

    ```sql
    ALTER TABLE mpm_check.old_instant ADD COLUMN extra INT, ALGORITHM=INSTANT;
    CALL partman.run_maintenance_table('mpm_check.old_instant', NULL, 0);
    SELECT status, message FROM partman.part_log ORDER BY id DESC LIMIT 1;
    ```

    Expected on 8.0.29 or later: an `alert` row that mentions `TOTAL_ROW_VERSIONS`, and no archive tables for
    `old_instant`. On an older Aurora engine: an `error` row from `EXCHANGE`, or success if that engine
    allows it. Record which.

14. **Export to S3.** Aurora: the `SELECT ... INTO OUTFILE S3` of [Exporting an archived
    partition to S3](#exporting-an-archived-partition-to-s3) on one archive table. Other services: `mysqldump`
    and `aws s3 cp`.

    ```sql
    SELECT COUNT(*) FROM mpm_check.old_p<date>;   -- the archive table you exported
    ```

    Expected: the object exists in the bucket, and its line count (minus the header for CSV) equals the count.

15. **Snapshot or point-in-time restore.** Take a snapshot, restore it to a new instance, and on the copy:

    ```sql
    SELECT @@event_scheduler;
    SELECT table_name, `partitions`, seconds_since_last_run FROM partman.status;
    SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 'mpm_check';
    ```

    Expected: `partman` is there with the same configuration, the archive tables taken before the snapshot are
    there, and the event runs on the copy if its parameter group has the scheduler on.

16. **Blue/green (RDS and Aurora).** Create a blue/green deployment. On blue:

    ```sql
    UPDATE partman.part_config SET premake = 10 WHERE table_name = 'events';
    CALL partman.run_maintenance_table('mpm_check.events', NULL, 0);
    ```

    On green (read-only):

    ```sql
    SELECT COUNT(*) FROM partman.partitions WHERE table_name = 'events';
    SELECT STATUS FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman';
    CALL partman.run_maintenance();
    ```

    Expected: green shows the same partition count as blue, the event is `SLAVESIDE_DISABLED` or
    `REPLICA_SIDE_DISABLED`, and the `CALL` does nothing. After the switchover, on the new writer: the event
    status, `@@event_scheduler`, and one successful run in `partman.part_log`.

17. **TLS and IAM accounts.**

    ```sql
    CREATE USER 'partman_cron'@'%' IDENTIFIED BY '...' REQUIRE SSL;
    GRANT EXECUTE ON PROCEDURE partman.run_maintenance TO 'partman_cron'@'%';
    ```

    Connect as `partman_cron` without TLS, then with TLS (`--ssl-mode=VERIFY_IDENTITY`), then with an IAM
    token if the service supports it, and run `CALL partman.run_maintenance();`.

    Expected: refused without TLS; with TLS the call succeeds and adds `part_log` rows only if there was work;
    `SELECT * FROM mpm_check.events LIMIT 1;` as that user is refused (no privilege on the table).

18. **Locked definer** (only if you use a dedicated definer).

    ```sql
    ALTER USER 'partman'@'%' ACCOUNT LOCK;
    CALL partman.run_maintenance();
    ```

    Expected: the call and the next event run still work, because `ACCOUNT LOCK` only stops logins.
    Unlock again if it does not.

19. **Clean up.**

    ```sql
    DROP DATABASE mpm_check;
    DROP DATABASE partman;
    ```

    Expected: no error. Drop the archive tables first if they are in another schema.
