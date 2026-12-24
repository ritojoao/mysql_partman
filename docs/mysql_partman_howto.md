# mysql_partman how-to

Worked examples. Each section says which version it needs; check
`SELECT partman.version();`. The reference is [mysql_partman.md](mysql_partman.md).

- [Daily partitions by time](#daily-partitions-by-time)
- [Partitions by id](#partitions-by-id)
- [Retention](#retention)
- [Preview before running](#preview-before-running)
- [Monitoring](#monitoring)
- [Rows ended up in pmax](#rows-ended-up-in-pmax)
- [Adopting a table that is already partitioned](#adopting-a-table-that-is-already-partitioned)
- [Partitioning an existing table](#partitioning-an-existing-table)
- [TIMESTAMP columns](#timestamp-columns)
- [Integer columns holding a Unix time](#integer-columns-holding-a-unix-time)
- [Tables partitioned by TO_DAYS, TO_SECONDS, YEAR or UNIX_TIMESTAMP](#tables-partitioned-by-to_days-to_seconds-year-or-unix_timestamp)
- [A layout without pmax](#a-layout-without-pmax)
- [One partition per id (LIST)](#one-partition-per-id-list)
- [UUIDv7 keys (experimental)](#uuidv7-keys-experimental)
- [Subpartitions](#subpartitions)
- [Backfilling old data](#backfilling-old-data)
- [Replication and failover](#replication-and-failover)
- [RDS and Aurora](#rds-and-aurora)
- [Running without root](#running-without-root)
- [Archiving and dropping retained tables](#archiving-and-dropping-retained-tables)
- [Removing partitioning](#removing-partitioning)

## Daily partitions by time

*0.1.0*

```sql
CREATE TABLE app.events (
  id         BIGINT NOT NULL AUTO_INCREMENT,
  created_at DATETIME NOT NULL,
  payload    JSON,
  PRIMARY KEY (id, created_at),
  KEY (created_at)
);

CALL partman.create_parent('app.events', 'created_at', 'time', '1 day', 7);
```

The primary key includes `created_at` because MySQL requires the partition column
in every unique key. On 2026-11-10 the table gets `p20261110` to `p20261117` and
`pmax`. From here on the hourly event keeps seven days ahead.

Other intervals: `'1 week'`, `'1 month'`, `'3 month'`, `'1 year'`; from 0.3.0 also
`'1 hour'`, `'15 minute'`. For sub-day intervals lower the event interval:

```sql
ALTER EVENT partman.run_maintenance_event ON SCHEDULE EVERY 10 MINUTE;
```

## Partitions by id

*0.1.0*

```sql
CREATE TABLE app.orders (
  id       BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  customer INT NOT NULL,
  total    DECIMAL(12,2) NOT NULL
);

CALL partman.create_parent('app.orders', 'id', 'id', '1000000', 4);
```

Partitions `p0`, `p1000000`, … each hold one million ids. Maintenance looks at
`MAX(id)` and keeps four partitions beyond the one being filled. Size the interval
so that four partitions take much longer to fill than the maintenance interval.

## Retention

*0.1.0*

```sql
-- keep 90 days, discard older data
UPDATE partman.part_config
   SET retention = '90 day', retention_keep_table = 0
 WHERE table_schema = 'app' AND table_name = 'events';

-- keep 90 days in the table, move older partitions to schema archive as plain tables
CREATE DATABASE IF NOT EXISTS archive;
UPDATE partman.part_config
   SET retention = '90 day', retention_keep_table = 1, retention_schema = 'archive'
 WHERE table_schema = 'app' AND table_name = 'events';
```

With `retention_keep_table = 1` each expired partition becomes a table such as
`archive.events_p20260801`. Dump and drop those on your own schedule (`bin/dump_partition.sh`
does both safely, see [Archiving and dropping retained tables](#archiving-and-dropping-retained-tables)).

For id tables retention is a count of ids: `retention = '50000000'` keeps the
partitions that overlap the newest fifty million ids.

## Preview before running

*0.1.0*

```sql
CALL partman.run_maintenance_table('app.events', NULL, 1);   -- before 0.3.0: ('app.events', TRUE)

SELECT action, statement, message
  FROM partman.part_log
 WHERE table_name = 'events' AND status = 'dry_run'
 ORDER BY id DESC;
```

Do this after changing `retention`, to see exactly which partitions would go.

## Monitoring

*0.1.0 for the log; 0.4.0 for the view and check_default.*

Three checks cover everything:

```sql
-- 1. errors and alerts in the last day
SELECT logged_at, table_schema, table_name, action, status, message
  FROM partman.part_log
 WHERE status IN ('error', 'alert') AND logged_at > NOW() - INTERVAL 1 DAY;

-- 2. maintenance is running, and each table has partitions ahead
SELECT table_schema, table_name, premade, premake, seconds_since_last_run, partitions_left
  FROM partman.status
 WHERE premade < premake OR seconds_since_last_run > 7200 OR maintenance_last_run IS NULL;

-- 3. nothing is in the catch-all
CALL partman.check_default(0);
```

All three should return nothing. With a Prometheus SQL exporter, export
`partman.status` as gauges labelled by schema and table.

## Rows ended up in pmax

*Automatic repair 0.1.0; threshold 0.3.0; manual procedure 0.6.0.*

This happens when maintenance did not run for longer than `premake` intervals, or
when a row arrives with a date in the future.

- Up to `pmax_repair_max_rows` rows (default 100000): the next maintenance run
  creates the partitions those rows belong to. The rows are copied once, with
  writes to the table blocked for that moment.
- More than that: maintenance only logs an `alert`. Pick a quiet time and run

  ```sql
  CALL partman.partition_data_proc('app.events', NULL, NULL);
  ```

  It works in slices (`batch_size` rows each, 10000 by default): every slice is one
  REORGANIZE that blocks writes while it moves its rows. Stop with `"batches": N` and
  call it again to resume; the table is not touched by maintenance until it finishes.

- A row far in the future (say year 2099) would need thousands of partitions.
  Maintenance refuses (`max_partitions_per_run`) and alerts. Fix or delete the row.

## Adopting a table that is already partitioned

*RANGE COLUMNS with a MAXVALUE partition: 0.1.0. Function-based layouts and
layouts without MAXVALUE: 0.5.0.*

```sql
CALL partman.create_parent('app.metrics', 'day', 'time', '1 month', 3);
```

Existing partitions keep their names and data. mysql_partman reads boundaries
from the data dictionary, so any naming scheme works. New partitions use
mysql_partman's names. If the last partition is not `MAXVALUE`, add one first
(a metadata-only change), or adopt the layout as it is with `create_partition` and the option `"pmax": false`
(`create_parent` takes no options):

```sql
ALTER TABLE app.metrics ADD PARTITION (PARTITION pmax VALUES LESS THAN (MAXVALUE));

-- or, without adding pmax
CALL partman.create_partition('app.metrics', 'day', '1 month', '{"premake": 3, "pmax": false}');
```

Coming from yahoo/mysql_partition_manager or a Zabbix partitioning script: disable
the old event or cron first, then adopt, then compare a dry run against what the
old tool would have done.

## Partitioning an existing table

The table must end up with the partition column in its primary key, and without
foreign keys. Three ways, from simplest to least disruptive.

### 1. Offline, in one statement

*0.6.0.* Blocks writes for the duration of a full table copy. Fine for small
tables or a maintenance window.

```sql
ALTER TABLE app.events DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('app.events', 'created_at', '1 month',
     '{"allow_copy": true, "start_partition": "2024-01-01"}');
```

Without `start_partition` the first partition is the one of the oldest row, and
the last one is `premake` intervals past the newest row. More than 8191 partitions is refused: raise the interval or start later (older rows then land in the first partition).

### 2. Online with an online schema change tool

*0.4.0 for the generated clause.* Best for large, busy tables.

```sql
-- on a scratch copy of the structure, to get the clause
CREATE TABLE scratch.events LIKE app.events;
ALTER TABLE scratch.events DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('scratch.events', 'created_at', '1 month', '{"start_partition": "2024-01-01"}');
CALL partman.dump_partitioned_table_definition('scratch.events');
```

Use the returned `PARTITION BY ...` clause:

```bash
gh-ost --database=app --table=events \
  --alter="DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at) PARTITION BY RANGE COLUMNS(created_at) (...)" \
  --execute
```

(`pt-online-schema-change --alter "..." D=app,t=events --execute` and
`spirit --alter "..."` take the same clause. `dry_run` of `create_partition` prints all three lines ready to edit; the spirit line only on MySQL.) When the tool finishes:

```sql
CALL partman.create_parent('app.events', 'created_at', 'time', '1 month', 4);  -- adopts
CALL partman.config_cleanup('scratch.events');
DROP TABLE scratch.events;
```

### 3. Online with mysql_partman only

*0.6.0.* Works when the application only inserts into the table (or can tolerate
a short write pause at the swap). The full recipe, with the checks, is in
[migrate_to_partman.md](migrate_to_partman.md).

```sql
CREATE TABLE app.events_new LIKE app.events;
ALTER TABLE app.events_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('app.events_new', 'created_at', '1 month', '{"start_partition": "2024-01-01"}');

-- copy in batches; stops and resumes where it left off, partitions are created ahead of each batch
CALL partman.partition_data_proc('app.events_new', 'app.events', '{"batch_size": 5000, "sleep": 1}');

-- a short pause: raise the counter of the new table, swap with one RENAME (no LOCK TABLES), copy what arrived meanwhile
SELECT MAX(id) INTO @copied FROM app.events_new;
SELECT AUTO_INCREMENT + 100000 INTO @c FROM information_schema.TABLES WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'events';
SET @s = CONCAT('ALTER TABLE app.events_new AUTO_INCREMENT = ', @c); PREPARE p FROM @s; EXECUTE p; DEALLOCATE PREPARE p;
RENAME TABLE app.events TO app.events_old, app.events_new TO app.events;
INSERT INTO app.events SELECT * FROM app.events_old WHERE id > @copied;

UPDATE partman.part_config SET table_name = 'events' WHERE table_schema = 'app' AND table_name = 'events_new';
```

Points that [migrate_to_partman.md](migrate_to_partman.md#b-new-table-partition_data_proc-swap) explains in full:
`LOCK TABLES` plus `RENAME TABLE` fails on MariaDB 11.4 (error 1192), so the recipe has none; raise the new table's
`AUTO_INCREMENT` before the `RENAME`, or the same id can end up twice; grants and views follow the name, triggers and
foreign keys stay with `events_old`; a transaction left open on the table makes the `RENAME` abort with error 1205
under a short `lock_wait_timeout`, with both names intact; and the rollback needs the `part_config` row moved back to
`events_new` before `config_cleanup('app.events_new')`.

A finished `partition_data_proc` starts from the beginning of the source when called
again, and rows that are already in the new table fail the batch with a duplicate
key. That is why the tail is a plain `INSERT ... SELECT` past the last key copied.
Rows updated or deleted in the source during the copy are not tracked; if the
table sees updates, use option 2.

## TIMESTAMP columns

*0.5.0.*

```sql
CREATE TABLE app.audit (
  id BIGINT NOT NULL AUTO_INCREMENT,
  ts TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id, ts)
);
CALL partman.create_partition('app.audit', 'ts', '1 day', NULL);
```

MySQL cannot use TIMESTAMP in `RANGE COLUMNS`, so the table is created with
`PARTITION BY RANGE (UNIX_TIMESTAMP(ts))` and integer bounds (`FLOOR(UNIX_TIMESTAMP(ts))` for
`TIMESTAMP(3)` and the other fractional columns). Day boundaries are local midnights of the session
time zone of the `create_partition` call, which is stored in `part_config.time_zone`. Every
maintenance run, manual call and `show_*` call for that table switches the session to the stored zone
and puts the caller's zone back afterwards (also on error), so the event, a cron job and your own
session all give the same boundaries whatever their `time_zone`. Set the zone you want before the call,
for example `SET time_zone = '+00:00'` (UTC is the simplest choice: no DST).
`show_partitions` and the `partitions` view display the bounds as date-times in that zone.

A named zone (`'America/Sao_Paulo'`) needs the time zone tables (`mysql_tzinfo_to_sql`; RDS and Aurora
have them, the official docker images do not); fixed offsets always work. With a named zone the daily
partitions follow the local midnight through a DST change. Do not change `time_zone` of a table
that already has partitions: the bounds stay where they are.

## Integer columns holding a Unix time

*0.5.0.*

```sql
CREATE TABLE app.metrics (
  id BIGINT NOT NULL AUTO_INCREMENT,
  ts_ms BIGINT NOT NULL,                  -- milliseconds since 1970-01-01 UTC
  PRIMARY KEY (id, ts_ms)
);
CALL partman.create_partition('app.metrics', 'ts_ms', '1 day', '{"epoch": "milliseconds", "premake": 7}');
```

The bound of each partition is the epoch value of the UTC midnight in that unit (seconds, milliseconds,
microseconds or nanoseconds), and names are UTC dates. The session time zone plays no part. The column
must hold every value up to the year 2100: seconds need `INT UNSIGNED` or `BIGINT` (a signed `INT` stops
in 2038), the other units need `BIGINT`. `show_partitions` shows date-times.

## Tables partitioned by TO_DAYS, TO_SECONDS, YEAR or UNIX_TIMESTAMP

*0.5.0.*

Older tables, and tables made by other tools, are often partitioned by a function of the column. They are
adopted as they are, and the new partitions use the same function:

```sql
-- PARTITION BY RANGE (TO_DAYS(created)) (p20261109 VALUES LESS THAN (740295), ..., pmax VALUES LESS THAN (MAXVALUE))
CALL partman.create_partition('app.events', 'created', '1 day', '{"premake": 7}');
CALL partman.create_partition('app.hourly', 'created', '1 hour', NULL);    -- RANGE (TO_SECONDS(created))
CALL partman.create_partition('app.yearly', 'created', '1 year', NULL);    -- RANGE (YEAR(created))
CALL partman.create_partition('app.audit',  'ts',      '1 day',  NULL);    -- RANGE (UNIX_TIMESTAMP(ts))
```

The bounds are integers, so do not read `information_schema` by eye: `show_partitions` and the `partitions` view
show date-times. `TO_DAYS` takes whole days or longer, `YEAR` whole years, `TO_SECONDS` any interval. The
last partition must be `pmax`; a table without one needs `"pmax": false` (next section). A `TIMESTAMP`
table keeps the session time zone of the adopting call (see [TIMESTAMP columns](#timestamp-columns)).
Anything else (`RANGE (MONTH(col))`, `DIV`, `HASH`) is refused and nothing is registered.

## A layout without pmax

*0.5.0.*

```sql
CALL partman.create_partition('app.events', 'created', '1 day', '{"premake": 14, "pmax": false}');
```

There is no catch-all partition: maintenance appends with `ALTER TABLE ... ADD PARTITION`, which copies
nothing, and a row beyond the last partition is refused by MySQL with `Table has no partition for value`.
That is what you want when a bad date should fail loudly instead of landing in `pmax`. Use a generous
`premake` and keep the event running, and watch `partman.status` (`premade`, `last_status`). Retention never
removes the last partition. To adopt a table that already ends in an ordinary bound, pass the same option.

## One partition per id (LIST)

*0.5.0.*

```sql
CREATE TABLE app.orders_by_shard (shard_id INT NOT NULL, order_id BIGINT NOT NULL, PRIMARY KEY (shard_id, order_id));
CALL partman.create_partition('app.orders_by_shard', 'shard_id', '1', '{"list": true, "premake": 4}');
```

One `LIST COLUMNS` partition per value, `p0`, `p1`, ... with `VALUES IN (n)`. Maintenance adds the next ids as
the highest id grows. Retention works by id: with retention `10` and a highest id of 50, the partitions of
ids below 40 go. Only for small id spaces, and only with interval `'1'`; an id without a partition cannot
be inserted. An existing `LIST COLUMNS` table with one id per partition is adopted with the same option.

## UUIDv7 keys (experimental)

*0.5.0, experimental.*

```sql
CREATE TABLE app.events (id BINARY(16) NOT NULL, payload JSON, PRIMARY KEY (id));
CALL partman.create_partition('app.events', 'id', '1 day', '{"uuid": "v7", "premake": 7}');
```

The first 48 bits of a UUIDv7 are the Unix time in milliseconds, so a `BINARY(16)` key partitions by time:
partitions are named by UTC date (`p20261110`) and hold the keys generated that day. MySQL has no UUIDv7 function: generate the values in the application and store the 16 bytes as they are.
If the server does not render `BINARY` bounds the way the code
expects, `create_partition` undoes its change and raises `partman: uuid7 control columns are not supported on this
server version`. Use it on tables you can rebuild; the layout may change before 1.0.

## Subpartitions

*0.7.0.* Many hot partitions on one table, or one huge partition per day: split each into HASH or KEY
subpartitions so a partition is several files and insert contention drops.

```sql
CREATE TABLE app.events (id BIGINT NOT NULL, created_at DATETIME NOT NULL, payload JSON,
                         PRIMARY KEY (id, created_at));
CALL partman.create_partition('app.events', 'created_at', '1 day',
  '{"premake": 4, "retention": "90 day", "sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 8}');
```

The control column and the subpartition expression columns must be in every unique key, as MySQL requires.
Retention is a `DROP` (no archive table: `EXCHANGE` is refused on subpartitions, so `retention_keep_table` stays 0).
Count the limit in subpartitions: 8192 / 8 leaves 1024 partitions, about 2.8 years of daily ones.
To take over a table that already has `SUBPARTITION BY HASH|KEY`, call `create_parent` as for any adoption; the
method and count are read from the table. To place new partitions in another directory, add
`"partition_data_directory": "/fast/mysql"` to the options (the directory must be in `innodb_directories`).

## Backfilling old data

*0.4.0.* Create the partitions first so the load does not go to the first
partition or to `pmax`:

```sql
CALL partman.create_partition_time('app.events', '2027-03-01');   -- everything up to March 2027
```

Partitions for the past cannot be inserted before existing ones without a
reorganize; set `start_partition` at creation, or use `partition_gap_fill` after
creating a wide first partition.

## Replication and failover

- Run maintenance only on the primary. The event is replicated disabled, and
  from 0.3.0 `run_maintenance()` returns at once on a read-only server, so a cron
  job pointed at every node is safe.
- After promoting a replica, enable the event there:

  ```sql
  ALTER EVENT partman.run_maintenance_event ENABLE;
  ```

- Managed failover (Aurora, InnoDB Cluster with a router): schedule externally
  against the writer endpoint, or enable the event on every node and let the
  read-only check sort it out.

## RDS and Aurora

- Install as the master user: `mysql -h <endpoint> -u admin -p < dist/mysql_partman--<version>.sql`.
- The master user has no `SUPER`. With the binary log on, creating a stored function then needs
  `log_bin_trust_function_creators = 1`, or the install stops with error 1419. On RDS and Aurora that is a
  setting in the DB (cluster) parameter group, not a `SET GLOBAL`. Check it with
  `SELECT @@log_bin_trust_function_creators, @@log_bin;` before installing.
- Set `event_scheduler = ON` in the DB (cluster) parameter group, or call
  `run_maintenance()` from EventBridge + Lambda, or any cron host.
- Once installed, mysql_partman itself needs no `SUPER`, no `SET GLOBAL` and no binary log control.

## Running without root

The routines run with the privileges of the account that installed them, so the install account is the
one that needs `ALTER`, `CREATE`, `DROP` on your tables. `bin/create_definer.sql` creates an account with
exactly what mysql_partman needs and no `SUPER`, `FILE`, `RELOAD` or `GRANT OPTION`:

```bash
# 1. edit the three SET lines at the top (name, host, password), then
mysql -u root -p < bin/create_definer.sql
# 2. the server must let non-SUPER accounts create stored functions while the binary log is on:
#    log_bin_trust_function_creators = 1 (an administrator sets it; on RDS and Aurora it is a
#    parameter group setting). Without it the install fails with error 1419.
# 3. build the install file with that definer and install it as that account
./build.sh --definer 'partman_owner@localhost'
mysql -u partman_owner -p < dist/mysql_partman--<version>.sql
# 4. EXECUTE on partman is administrator access; applications get the views only
mysql -u root -p -e "GRANT EXECUTE ON partman.* TO 'dba'@'%'"
mysql -u root -p -e "GRANT SELECT ON partman.status TO 'app'@'%'; GRANT SELECT ON partman.partitions TO 'app'@'%'"
```

When the file grants on `*.*` you may prefer one grant per schema: the file ends with a commented variant.
A privilege that is missing later is not silent: maintenance logs an `error` row such as
`ALTER command denied to user 'partman_owner'@'localhost'` (errno 1142) and `maintenance_last_run` turns NULL,
which the `status` view and the monitoring queries already alert on. Without `PROCESS` and the two
`performance_schema` grants the long-transaction pre-check does nothing, quietly.

## Archiving and dropping retained tables

With `retention_keep_table = 1` the expired partitions stay as tables (`events_p20260801`, ...).
To move them to cold storage and free the space, dump each one, verify it and drop it:

```bash
# credentials in a mode-600 option file, never on the command line
cat > ~/.partman-dump.cnf <<'CNF'
[client]
user=archiver
password=...
host=db.example.com
CNF
chmod 600 ~/.partman-dump.cnf

bin/dump_partition.sh --defaults-file ~/.partman-dump.cnf --dry-run app_archive.events_p20260801   # look first
bin/dump_partition.sh --defaults-file ~/.partman-dump.cnf --output-dir /backup/archive --drop app_archive.events_p20260801
```

The script writes `<schema>.<table>.<time>.sql.gz`, a `.sha256` file and a `.meta` file with the row
count, verifies all three against the table, and drops the table only then. To copy the files to object
storage first and drop later, run without `--drop`, and when the copy is in place:

```bash
bin/dump_partition.sh --defaults-file ~/.partman-dump.cnf --verify /backup/archive/app_archive.events_p20260801.<time>.sql.gz --drop
```

It refuses a table that still has partitions or that partman manages, so it cannot remove live data.
Restore with `gzip -dc dump.sql.gz | mysql target_schema`. The account needs `SELECT` and `LOCK TABLES`
on the archive schema, and `DROP` to use `--drop`.

## Removing partitioning

*0.4.0 / 0.6.0.*

```sql
-- stop managing, keep the partitions as they are
CALL partman.config_cleanup('app.events');

-- back to a plain table, one blocking copy
CALL partman.undo_partition('app.events', 0);

-- back to a plain table in batches
CREATE TABLE app.events_plain LIKE app.events;
ALTER TABLE app.events_plain REMOVE PARTITIONING;
CALL partman.undo_partition_proc('app.events', 'app.events_plain', '{"batch_size": 5000}');
```
