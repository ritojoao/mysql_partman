# Usage guide

The long-form walkthrough that used to be the README: install notes, every `create_partition` option, layouts, maintenance, retention, settings, monitoring, data movement and manual procedures. The reference for each object is [mysql_partman.md](mysql_partman.md). Version 1.2.0 is the latest release.

## Why

MySQL has native partitioning but no maintained tool to run it day to day.
The usual answer is a stored procedure and an EVENT copied from a blog post.
The closest project, yahoo/mysql_partition_manager, was archived in 2020.

## Install

```bash
mysql -u root -p < dist/mysql_partman--1.2.0.sql
```

The install file is `dist/mysql_partman--X.Y.Z.sql` in a clone, or attached to each GitHub release on its own; the release also carries `mysql_partman-X.Y.Z.tar.gz` (dist file, `updates/`, `bin/`, `docs/`) and `SHA256SUMS` to verify them with `sha256sum -c SHA256SUMS` (see [upgrading.md](upgrading.md)).

To upgrade an existing install, use `bin/upgrade.sh` or apply the files in `updates/` in order, then the install file. The steps for every version, including the table changes of each, are in [upgrading.md](upgrading.md). The install file refuses to run on an old table layout.

`./build.sh` is only needed by developers: it assembles the files in `sql/` into
that `dist/` file, which is committed.

This creates the `partman` schema with `part_config`, `part_log`, `part_settings`,
`part_async_queue`, the functions and procedures, two views and two events (an hourly one, and `partition_data_async_event`, which stays disabled). Running it again keeps the tables and the event
(it is created with `CREATE EVENT IF NOT EXISTS`) and replaces the routines and views. To change the event
schedule use `ALTER EVENT`, see the reference. Remove everything with `DROP DATABASE partman;`.

With the binary log on, MySQL lets only an account with `SUPER` create a stored function unless
`log_bin_trust_function_creators = 1`. An installer without `SUPER` gets error 1419 otherwise. Set the variable
before installing (on RDS and Aurora it is a parameter group setting); the install file itself runs no `SET GLOBAL`.

The routines run as their definer (the user that installed them), so that user
needs `ALTER`, `CREATE`, `DROP` and `SELECT` on the managed tables.
To keep root out of it, `bin/create_definer.sql` creates a least-privilege owner account
(no `SUPER`, `FILE` or `GRANT OPTION`) and `./build.sh --definer 'partman_owner@localhost'`
builds the install file for it; `EXECUTE ON partman.*` is for administrator accounts only.
See [Scripts in the reference](mysql_partman.md#scripts).

## Usage

### Put a table under management

```sql
CREATE TABLE app.events (
  id         BIGINT NOT NULL AUTO_INCREMENT,
  created_at DATETIME NOT NULL,
  payload    JSON,
  PRIMARY KEY (id, created_at)
);

CALL partman.create_parent('app.events', 'created_at', 'time', '1 day', 4);
```

`create_parent(table, column, type, interval, premake)`:

| argument | values |
|---|---|
| `table` | `'schema.table'`, always schema-qualified |
| `column` | `DATE`, `DATETIME` or `TIMESTAMP` (`DATETIME` or `TIMESTAMP` only for second, minute and hour) for `time`, any integer type for `id`; an integer column with the `epoch` option is a `time` column, a `BINARY(16)` column with the `uuid` option holds UUIDv7 or UUIDv1, and a `CHAR`/`VARCHAR` column holds a UUIDv7 as text (`uuid`) or a time as text (`text_format`) (`create_partition` only) |
| `type` | `'time'` or `'id'` |
| `interval` | `'<n> <unit>'` with unit `second`, `minute`, `hour`, `day`, `week`, `month` or `year` (plural accepted, for example `'15 minutes'`, `'2 week'`), the aliases `hourly`, `daily`, `weekly`, `monthly`, `quarterly` (= `'3 month'`), `yearly`, or an integer such as `'1000000'` for `id`. Second, minute and hour intervals need a `DATETIME` or `TIMESTAMP` column and must divide one day evenly (`'30 second'`, `'10 minute'`, `'6 hour'`; not `'7 minute'`); a 1 second interval is 86400 partitions a day, so it needs a short `retention`, and the `max_partitions_per_run` guard stops catch-up after a gap |
| `premake` | partitions kept ahead of the current one; `NULL` means the setting `default_premake` (4) |

The table must be either:

- empty and unpartitioned: it gets `PARTITION BY RANGE COLUMNS(column)` with the
  current period, `premake` periods ahead and a `pmax` catch-all (a `TIMESTAMP` column
  gets `PARTITION BY RANGE (UNIX_TIMESTAMP(column))` with integer bounds, see below); or
- already partitioned by `RANGE COLUMNS(column)`, `RANGE (TO_DAYS|TO_SECONDS|YEAR|UNIX_TIMESTAMP(column))`
  (including the integer epoch and UUIDv7 forms) with `PARTITION pmax VALUES LESS THAN (MAXVALUE)` last, or
  by `LIST COLUMNS(id)` with one id per partition: the layout is adopted as is and maintenance runs once to
  fill in the premake. A layout with no `pmax` is adopted with `"pmax": false`, a `LIST` table with
  `"list": true`; see [Layouts and adoption](#layouts-and-adoption).

`create_partition(table, column, interval, options)` is the same call with the type
read from the column (`DATE`/`DATETIME`/`TIMESTAMP` is `time`, integer is `id`, integer with `epoch` is `time`) and the rest in
a JSON object. `create_parent` is a thin wrapper over it:

```sql
CALL partman.create_partition('app.events', 'created_at', '1 day', '{"premake": 7}');
CALL partman.create_partition('app.events', 'created_at', '1 month',
     '{"premake": 2, "start_partition": "2026-02-20", "date_trunc_interval": "month",
       "retention": "12 month", "infinite_time_partitions": false, "maintenance_order": 10}');
CALL partman.create_partition('app.orders', 'id', '1000', '{"premake": 2, "offset_id": 1}');
```

| option | applies to | meaning |
|---|---|---|
| `premake` | both | integer 1..8000 (`create_parent` also accepts 0); default is the `default_premake` setting |
| `start_partition` | both | first partition: a date or `'YYYY-MM-DD hh:mm:ss'` string for `time`, an integer for `id`; aligned down to the grid; not accepted for an already partitioned table |
| `offset_id` | `id` | 0 to interval - 1; boundaries fall on `offset + n * interval` |
| `date_trunc_interval` | `time` | `day`, `week`, `month`, `quarter` or `year`, not finer than the interval; truncates the first boundary |
| `automatic_maintenance` | both | `'on'`/`'off'` or true/false/1/0 |
| `infinite_time_partitions` | `time` | true (default): premake from `NOW()`; false: from `MAX(column)`, and an empty table gets nothing |
| `epoch` | `time` | `'seconds'`, `'milliseconds'`, `'microseconds'` or `'nanoseconds'` (or `'none'`, the default) on an integer column that holds a Unix time; bounds are the integer epoch value of the boundary in UTC |
| `pmax` | both | `false`: no catch-all partition; maintenance grows the layout with `ADD PARTITION`, and an insert beyond the last partition fails |
| `list` | `id` | `true`, interval `'1'` only: `LIST COLUMNS`, one partition per id, no catch-all |
| `uuid` | `time` | `'v7'` (experimental): a `BINARY(16)` column of UUIDv7 values, bounds are the smallest UUID of each boundary instant in UTC; `'v7'` also takes a `CHAR`/`VARCHAR` of 36 or more characters, and `'v1'` a `BINARY(16)` filled by `UUID_TO_BIN(UUID(), 1)` |
| `text_format` | `time` | `'datetime'`, `'date'`, `'compact'`, `'iso8601'` or `'yyyymmdd'`: a `CHAR`/`VARCHAR` column holds a time as fixed-width text; not with `epoch` or `uuid` |
| `time_encoder`, `time_decoder` | `time` | (0.9.0) two functions `'schema.function'` that turn an instant into the value of an integer or `CHAR`/`VARCHAR` column and back (a ULID or snowflake id); both or neither, not with `text_format`, `epoch` or `uuid`; see [Custom encoder](mysql_partman.md#custom-encoder) |
| `allow_copy` | both | `true`: partition a table that has rows with one blocking `ALTER TABLE`; the partitions cover the existing rows (see [docs/migrate_to_partman.md](migrate_to_partman.md)) |
| `retention`, `retention_keep_table`, `retention_schema`, `retention_keep_index` | both | as in `part_config`; `retention_schema` must exist |
| `maintenance_order` | both | integer or `null` |
| `dry_run` | both | `true` (a JSON boolean): validate and return the `ALTER` and the gh-ost, pt-online-schema-change and spirit (MySQL only) command lines; change nothing |
| `sub_partition_method`, `sub_partition_expr`, `sub_partitions` | both | HASH or KEY subpartitions, all three or none: `"hash"` or `"key"`, an expression or column list, 1 to 1024 |
| `partition_data_directory` | both | `DATA DIRECTORY` of the partitions created from then on |
| `datetime_string` | `time` | `DATE_FORMAT` pattern (`%Y %m %d %H %i %s` and `_`) for the date part of partition names |

`NULL` options mean all defaults. A key that is unknown, a wrong type or an
out-of-range value is an error that names the key.

### Layouts and adoption

`part_config.partition_method` records the form of each table: `range_columns`,
`range_unix_timestamp`, `range_int_epoch`, `range_to_days`, `range_to_seconds`, `range_year`,
`range_columns_uuid7`, `range_columns_uuid7_text`, `range_columns_uuid1`, `range_columns_text` and `list_columns`. An existing layout is detected and kept; new tables
get `RANGE COLUMNS` (`RANGE (UNIX_TIMESTAMP())` for `TIMESTAMP`). `has_pmax` is 0 for tables
created or adopted with `"pmax": false` and for every `LIST` table: they are grown with
`ADD PARTITION`, retention keeps the last partition, and `check_default` skips them.
`TO_DAYS`, `TO_SECONDS` and `YEAR` bounds are integers that `show_partitions` and the
`partitions` view show as date-times. The `uuid` option is experimental: it needs the server
to return `BINARY` bounds in a form that can be read back, and says
`partman: uuid7 control columns are not supported on this server version` when it does not.
Details: [mysql_partman.md](mysql_partman.md), recipes: [mysql_partman_howto.md](mysql_partman_howto.md).

### TIMESTAMP columns and integer epoch columns

`RANGE COLUMNS` does not accept `TIMESTAMP`, so a `TIMESTAMP` column is partitioned
`BY RANGE (UNIX_TIMESTAMP(column))` (`FLOOR(UNIX_TIMESTAMP(column))` for `TIMESTAMP(n)`, whose
`UNIX_TIMESTAMP` is a `DECIMAL`). The bounds are integers, so they depend on a time zone: the
zone of the session that ran `create_partition` is stored in `part_config.time_zone`, and every
maintenance and manual call sets the session zone to it and restores the caller's zone
afterwards, also on error. Partition names are the local dates of that zone, daily bounds are
local midnights (a DST change shifts the offset, not the local midnight). A named zone such as
`'America/Sao_Paulo'` needs the time zone tables (`mysql_tzinfo_to_sql`; RDS and Aurora have
them); fixed offsets (`'+00:00'`) always work. Change `time_zone` only together with a rebuild of
the bounds. `UNIX_TIMESTAMP` is 0 outside 1970..3001 (8.0.28 and later), so such bounds are refused.

An integer column with `{"epoch": "seconds"}` (or `milliseconds`, `microseconds`, `nanoseconds`)
is partitioned `BY RANGE COLUMNS(column)` with the Unix time of the boundary in that unit,
always computed in UTC whatever the session zone, and "now" is `UTC_TIMESTAMP()`. The column must
hold every value up to the year 2100: seconds need `INT UNSIGNED` or wider, milliseconds,
microseconds and nanoseconds need `BIGINT`; otherwise `create_partition` says so. `epoch` on a
non-integer column is an error. Retention, premake, `infinite_time_partitions = 0`, `pmax`
repair, gap fill, the manual procedures and the `show_*` procedures all work as for other time
tables, and show the bounds as date-times (a `TIMESTAMP` table in its own zone, an epoch table in UTC).

The example above, on 2026-11-10, gives:

```
p20261110  VALUES LESS THAN ('2026-11-11 00:00:00')
p20261111  ...
p20261114  VALUES LESS THAN ('2026-11-15 00:00:00')
pmax       VALUES LESS THAN (MAXVALUE)
```

Partition names come from the lower bound: `p20261110` (day, week), `p202611`
(month), `p2026` (year), `p1000000` (id). Weeks start on Monday.

### Run maintenance

```sql
CALL partman.run_maintenance();                          -- every table with automatic_maintenance = 1
CALL partman.run_maintenance_table('app.events', NULL, FALSE); -- one table
CALL partman.run_maintenance_table('app.events', NULL, TRUE);  -- dry run, returns the plan
CALL partman.run_maintenance_proc(2, NULL);              -- same as run_maintenance(), 2 s between tables
CALL partman.run_maintenance_schema('app');              -- only the tables of schema app
```

`run_maintenance_table(table, analyze, dry_run)` and `run_maintenance_proc(wait, analyze)`
accept `analyze`: `1` analyzes, `0` does not, `NULL` follows the table column and the setting. `run_maintenance()` and
`run_maintenance_proc` run tables one at a time in `maintenance_order` (lowest first, `NULL`
last, then schema and name) and pause `wait` seconds between tables (`NULL` uses the
`maintenance_wait` setting, 0 does not pause). Every `part_log` row of one call shares a
`run_id`; `maintenance_last_run` is `NOW()` after a successful run and `NULL` after an error.

For each table, maintenance:

1. Checks that `pmax` is empty. Rows there are logged as an `alert`.
2. Adds partitions by splitting `pmax` with one `REORGANIZE PARTITION`. While `pmax`
   is empty this only touches metadata. For `time` the target is `premake` periods
   past the one holding `NOW()` (or `MAX(column)` when `infinite_time_partitions` is 0); for `id` it is `premake` intervals past the one
   holding `MAX(column)`. If `pmax` had rows, the new partitions also cover them,
   which moves those rows once.
3. When partitions were added and analyze is on (the `analyze` argument, else `analyze_new_partition`,
   else the `analyze` setting), runs `ANALYZE PARTITION` on the one that stopped being current.
4. Applies retention, if set.

A dry run writes every statement it would run to `part_log` with status `dry_run`,
returns them as a result set (`action`, `statement`, `message`) and changes nothing. Runs are serialized with `GET_LOCK('partman.maintenance')`;
a second concurrent run logs `skip` and returns. An error on one table is logged
and the run moves on to the next.

`run_maintenance()` returns at once on a `read_only` or `super_read_only` server (setting
`skip_read_only`), skips a table while a transaction older than `long_trx_threshold`
seconds holds a metadata lock on it (it needs `performance_schema`), and at the end purges
`part_log` rows older than `log_retention_days` (purged by `run_maintenance()`, `run_maintenance_proc()` and `run_maintenance_schema()` (and the events that call them); not in a dry run, and not for `run_maintenance_table` of one table; with `p_table` NULL it purges like `run_maintenance()`).

The installed event calls `run_maintenance()` every hour. It needs `event_scheduler = ON`,
which is the default since MySQL 8.0 but not on RDS and Aurora, where it is set in the
parameter group (elsewhere: `SET PERSIST event_scheduler = ON;`). Or skip the event and call `run_maintenance()` from cron. On replicas, events
replicated from the primary are disabled, so only the primary runs them.

### Retention

```sql
-- expire partitions whose whole range is older than 90 days (archived by default: retention_keep_table = 1)
UPDATE partman.part_config SET retention = '90 day' WHERE table_schema = 'app' AND table_name = 'events';

-- keep the data: EXCHANGE each expired partition into its own table, then drop the empty partition
UPDATE partman.part_config
   SET retention = '90 day', retention_keep_table = 1, retention_schema = 'archive'
 WHERE table_schema = 'app' AND table_name = 'events';
```

A partition expires when its upper bound is at or below `NOW() - retention`
(`time`) or `MAX(column) - retention` (`id`). The last partition before `pmax` is
never dropped. Archive tables are named `<table>_<partition>` (for example
`archive.events_p20260801`) in `retention_schema`, or in the table's own schema
when it is `NULL`. Names over 64 characters become `<table prefix>_<8 hex of SHA-256>_<partition>`.
An empty archive table left by an interrupted run is reused; one that holds rows while the
partition also has rows is never overwritten: retention logs an error for that partition and
goes on. The same holds for any statement that fails for one partition: the others are still
archived, oldest first, and the next run retries the one that stayed. Tables with columns added by `ALGORITHM=INSTANT` cannot use `EXCHANGE`: retention logs
an `alert` and is skipped (premake continues) until the table is rebuilt.

`bin/dump_partition.sh SCHEMA.TABLE` dumps one archive table with `mysqldump`, writes a SHA-256
file, verifies the dump (checksum, row count against the table) and, with `--drop`, drops the table
only after the verification passed. It refuses tables that are still partitioned or managed, never
takes a password on the command line, and has `--dry-run`. See [Scripts in the reference](mysql_partman.md#scripts).

### Settings

All per table, in `partman.part_config`:

| column | default | meaning |
|---|---|---|
| `premake` | 4 | partitions kept ahead |
| `retention` | `NULL` | same format as the interval; `NULL` keeps everything |
| `retention_keep_table` | 1 | 1 = archive with EXCHANGE instead of dropping |
| `retention_schema` | `NULL` | schema for archive tables |
| `max_partitions_per_run` | 100 | refuse to add more than this in one run (guards against a far-future row in `pmax`); on an `id` table the same run then skips retention, which is measured from `MAX(control)`, and logs a `retention` alert |
| `lock_wait_timeout` | 5 | seconds, set for the session before each table's statements |
| `lock_retries` | 3 | extra attempts after a lock wait timeout or deadlock |
| `lock_retry_sleep` | 2 | seconds between attempts |
| `automatic_maintenance` | 1 | 0 = skipped by `run_maintenance()` |
| `infinite_time_partitions` | 1 | 0 = premake from `MAX(column)` instead of `NOW()` |
| `maintenance_order` | `NULL` | lower runs first; `NULL` last |
| `retention_keep_index` | 1 | 0 = drop the archive table's secondary indexes |
| `pmax_repair_max_rows` | 100000 | more rows than this in `pmax`: alert, no reorganize |
| `long_trx_threshold` | 60 | seconds; a transaction this old holding a metadata lock makes the table be skipped; 0 disables |
| `analyze_new_partition` | `NULL` | 1 or 0 overrides the `analyze` setting for this table |

Retention with `retention_keep_table = 1` moves the expired partition with `EXCHANGE PARTITION` into a plain table,
and so needs both tables as InnoDB tablespaces of their own: run with `innodb_file_per_table = ON` (the default),
as [design_large_drop.md](design_large_drop.md) assumes. MySQL does not put partitioned tables in a shared
tablespace. mysql_partman does not read the variable itself; with it `OFF` the failure is the server's. If
`EXCHANGE` is refused for another reason (definitions that differ, instant columns), see the `alert` rows in
[log_and_errors.md](log_and_errors.md).

Global settings are in `partman.part_settings`: `maintenance_wait`, `analyze` (`off`),
`skip_read_only` (`on`), `log_retention_days` (90, 0 keeps everything), `default_premake`, `test_hooks` (`off`; tests only, see [testing.md](testing.md)) and `schema_lock_wait` (60 s that
`run_maintenance_schema` waits for another run before it skips; 0 skips at once).

### Monitoring

Everything maintenance does lands in `partman.part_log`. Alert on `error` and
`alert` rows:

```sql
SELECT logged_at, table_schema, table_name, action, status, message
  FROM partman.part_log
 WHERE status IN ('error', 'alert') AND logged_at > NOW() - INTERVAL 1 DAY;
```

| status | meaning |
|---|---|
| `ok` | statement ran |
| `dry_run` | statement logged, not run |
| `retry` | lock wait timeout or deadlock, will retry |
| `error` | gave up; `message` has the errno |
| `alert` | rows in `pmax`, or more partitions needed than `max_partitions_per_run` or 8192 |
| `skip` | another run holds the maintenance lock |
| `skipped` | server is read-only, or a long transaction holds a metadata lock on the table |

### Existing tables: moving data in and out

```sql
-- offline, one blocking copy: the partitions cover the rows already there
CALL partman.create_partition('app.events', 'created_at', '1 day', '{"allow_copy": true}');

-- online: an empty partitioned table filled in batches from the old one, then a RENAME swap
CALL partman.create_partition('app.events_new', 'created_at', '1 day', '{"start_partition": "2024-01-01"}');
CALL partman.partition_data_proc('app.events_new', 'app.events', '{"batch_size": 5000, "sleep": 1}');

-- rows waiting in pmax: create their partitions in bounded slices
CALL partman.partition_data_proc('app.events', NULL, '{"batch_size": 50000}');

-- the same without a blocking REORGANIZE: rows go out through a staging table and come back (0.8.0)
CALL partman.partition_data_proc('app.events', NULL, '{"method": "stage", "batch_size": 5000}');

-- pause while the server is busy: wait while Threads_running is above 40, give up after 120 seconds (0.9.0)
CALL partman.partition_data_proc('app.events_new', 'app.events', '{"max_threads_running": 40, "max_wait": 120}');
-- the same limits, plus max_history_length and max_applier_queue (Group Replication), work in undo_partition_proc

-- the way back
CALL partman.undo_partition('app.events', 0);                                    -- one blocking copy
CALL partman.undo_partition_proc('app.events', 'app.events_plain', '{"batch_size": 5000}');
```

Batches are keyset pages by the primary key, one transaction each, and a stopped or failed run resumes
where it left off. Maintenance skips the table meanwhile. All three migration paths, with the swap and the
checks, are in [docs/migrate_to_partman.md](migrate_to_partman.md).

#### Rows in pmax

`check_default` or the maintenance `alert` says rows are waiting in `pmax`: a row came in beyond the
last partition, and maintenance will not reorganize more than `pmax_repair_max_rows` of them. Choose how to
drain them:

1. Few rows, quiet hour: raise `pmax_repair_max_rows` and let maintenance reorganize once, or call
   `partition_data_proc('app.events', NULL, NULL)` (slices of 10000 rows; each slice blocks writes to the
   rows it moves).
2. Many rows, no window: `partition_data_proc('app.events', NULL, '{"method": "stage", "batch_size": 5000}')`.
   Only the rows of one batch are locked at a time. Between the two phases the rows are in the staging
   table (`app.events_pmax_stage`), so they are not visible in `app.events` until phase `in` copies them back.
   Use `"batches": N` to run it in pieces, and call it again with the same options to resume.
3. Stopped or failed: `SELECT partition_data_in_progress, partition_data_position FROM partman.part_config`
   shows the phase. Never drop the staging table by hand while the marker is set: the rows still in it are
   not anywhere else.
4. Tables with triggers need `"allow_triggers": true`; a table without a pmax partition has nothing to drain.
5. Not wanting to wait for the call: queue the drain and let the event work it off, one `partition_data_proc` run per minute.

```sql
CALL partman.partition_data_async('app.events', '{"batch_size": 5000, "batches": 20}');
ALTER EVENT partman.partition_data_async_event ENABLE;   -- needs event_scheduler=ON
SELECT id, status, runs, message FROM partman.part_async_queue ORDER BY id;
CALL partman.partition_data_async_cancel(1);              -- stop a job
```

   A job is `pending` until pmax is empty, then `done`. Without the scheduler, `CALL partman.partition_data_async_run()` does one tick by hand.

#### Pausing when replicas lag

A source cannot read the lag of its asynchronous replicas in SQL, so the pause is an external flag on the source
(0.9.0), as in gh-ost and freno. Something that watches the replicas sets it with `partman.throttle_set(reason, seconds)`
and clears it with `partman.throttle_clear()`; `partition_data_proc` and `undo_partition_proc` read it before every batch,
whatever limit options they were given, and wait while it is on. `bin/throttle_on_replica_lag.sh` is a ready cron example:

```
* * * * *  /opt/mysql_partman/bin/throttle_on_replica_lag.sh --defaults-extra-file=/etc/partman/throttle.cnf --host src.example.com --user partman_watch --max-lag 30 --expiry 120 replica1.example.com replica2.example.com
```

The credentials are in `/etc/partman/throttle.cnf` (`[client]`, `password=...`, mode 600), not in the crontab or on the
command line. The script reads `SHOW ALL SLAVES STATUS` on each replica (MariaDB), else `SHOW REPLICA STATUS`, else
`SHOW SLAVE STATUS`. Each client call is limited by `--query-timeout` (default 20 s, needs `timeout` or `gtimeout`).
The options also take the form `--option=value`. The account needs `REPLICATION CLIENT` (MySQL) or `REPLICA MONITOR`
(MariaDB) on the replicas. It sets the flag when the worst lag is over `--max-lag` (30 here), or when any replica's SQL thread is stopped, its
lag is NULL or not a whole number, it is not a replica (empty status) or it cannot be read (the client's error goes to
stderr); with several replication channels on one replica the largest lag counts and a stopped or NULL channel counts as
lagging. Otherwise it clears the flag. The watcher owns only a flag whose reason starts with the tag
`throttle_on_replica_lag: ` (all its reasons do): it clears the flag only when the reason starts with that tag, and it sets the flag only when there is no row, the
row is its own or the row has expired, each in one statement. A flag you set by hand (below) is never cleared or
overwritten by it, so do not start a manual reason with that tag. Because it writes `partman.part_throttle`
directly, its account needs `SELECT`, `INSERT`, `UPDATE` and `DELETE` on that table, not only `EXECUTE`. The flag
expires after `--expiry` seconds, so if the cron job dies the moves resume instead of waiting for ever. A run waits up
to `max_wait` seconds (default 60) and then stops with the position kept and `paused: throttled: throttle_on_replica_lag: replica db2 lag 45 s > 30
for 60 s, run stopped` in `part_log`; run it again to resume.

```sql
CALL partman.partition_data_proc('app.events_new', 'app.events', '{"batch_size": 5000, "max_wait": 600}');
SELECT partman.throttle_status();        -- off, or on: <reason>, until <time> UTC
CALL partman.throttle_set('maintenance window', NULL);   -- by hand, until throttle_clear
CALL partman.throttle_clear();
```

### Inspect and operate by hand

Version 0.4.0 adds procedures for looking at the tables and for doing once what
maintenance does on a schedule. Each also leaves its rows in the session table
`partman.partman_result`; `SET @partman_quiet = 1` stops the result set from being sent.

```sql
CALL partman.show_partitions('app.events', 'DESC');     -- bounds, rows, sizes, current, pmax
CALL partman.show_partition_info('app.events', 'p20261110');
CALL partman.show_partition_name('app.events', '2026-12-25');  -- name it would get, exists or not
CALL partman.check_default(1);                          -- managed tables with rows in pmax
CALL partman.check_unique(NULL);                        -- unique keys and what partitioning means for them
CALL partman.run_analyze('app.events');                 -- ANALYZE TABLE, logged; NULL = all tables
CALL partman.create_partition_time('app.events', '2027-03-01 00:00:00');  -- partitions up to a date, for a backfill
CALL partman.drop_partition_time('app.events', '90 day', 1, NULL, 1);     -- retention once, dry run
CALL partman.drop_partition('app.events', '{"retention": "90 day", "keep_table": true, "keep_index": false, "reference_timestamp": "2026-12-31 00:00:00", "dry_run": true}');  -- options form, replay against a date
CALL partman.partition_gap_fill('app.events', 1);       -- split partitions wider than the interval, dry run
CALL partman.dump_partitioned_table_definition('app.events');  -- PARTITION BY clause, create_partition call, UPDATE
CALL partman.config_cleanup('app.events');              -- stop managing; table and data stay
```

Two views for monitoring and exporters: `partman.partitions` (every partition of every
managed table, with bounds and statistics) and `partman.status` (one row per table:
partitions, premade versus `premake`, `pmax` rows, last run, last status, errors and
alerts in 24 hours, distance to the 8192 limit).

```sql
SELECT table_name, premade, premake, last_status, errors_24h FROM partman.status;
```

The views read `information_schema` as the caller, and MySQL shows a table's partitions only to accounts that hold
a privilege on the table. A caller without one sees no rows in `partitions` and `status` for that table.

The full reference is [docs/mysql_partman.md](mysql_partman.md).

## Tests (summary)

The suite needs Docker and starts one container per image, one at a time
(about 900 MB each), named `mpm-<image>` (`mpm-<image>-<tag>` with `MPM_TAG=<tag>`, so two suites can run side by side), and removes it at the end:

```bash
tests/run.sh
MPM_IMAGES="mysql:8.4" tests/run.sh
```

Tests are TAP files written in SQL on a small library (`tests/tap/tap.sql`):
`tests/test-*.sql` run in one session with the clock fixed by `tap.set_now`, and
`tests/shell/test-*.sh` cover cases that need a second session (lock retry,
concurrent runs, long transactions, read-only servers, the event scheduler).
`MPM_TESTS="tests/test-time-*.sql"` picks files. `tests/run-local.sh -h HOST -P PORT -u USER [-p PASSWORD]`
runs the same files against an existing server (it drops schemas `t`, `t_archive`
and `tap` and truncates the partman tables). Covered: daily, weekly, monthly,
quarterly and yearly time partitions, id partitions (including values above 2^32),
premake, DROP and EXCHANGE retention, rows in `pmax`, `max_partitions_per_run`,
error isolation between tables, dry run, adopting a monthly DATE layout,
create_parent rejections, settings, lock wait retry, concurrent runs, hourly and
10 minute intervals, archive names over 64 characters, interrupted archives,
ANALYZE, `part_log` purge, INSTANT columns, the long-transaction pre-check, the least-privilege install and the archive dump tool, and the inspection and manual-operation procedures and views of 0.4.0, `TIMESTAMP` tables with fixed-offset time zones and integer epoch columns (0.5.0), `allow_copy`, `partition_data_proc`, `undo_partition` and `undo_partition_proc` (0.6.0), HASH and KEY subpartitions and partition data directories (0.7.0). CI runs
the matrix on GitHub Actions. Layout, library reference and roadmap: [docs/testing.md](testing.md).

## MySQL constraints the design works around

- RANGE has no DEFAULT partition. `REORGANIZE PARTITION` on MAXVALUE rewrites its rows, so MAXVALUE must stay empty.
- Every unique key must include the partitioning column.
- Partitioned tables cannot have foreign keys.
- Partition ALTERs take a metadata lock.
- At most 8192 partitions per table.
- `event_scheduler` is ON by default since MySQL 8.0, but OFF in the default RDS and Aurora parameter groups.
- `RANGE COLUMNS` does not accept `TIMESTAMP`: those tables use `RANGE (UNIX_TIMESTAMP(column))` and a stored time zone.

## Known limits of this cut

- A table with rows is partitioned only on request: `allow_copy` (one blocking copy) or an empty partitioned table filled by `partition_data_proc`. See [docs/migrate_to_partman.md](migrate_to_partman.md).
- `id` maintenance reads `MAX(column)`, so the column should lead an index.
- Checking `pmax` counts at most `pmax_repair_max_rows + 1` of its rows, which is cheap while it stays small.
- `part_config` keys tables by schema and name in the default collation, which ignores case. On a server with
  `lower_case_table_names = 0`, two tables whose names differ only in case (`app.Orders` and `app.orders`) cannot
  both be managed.
- `time` boundaries follow `NOW()` in the session time zone (the stored `time_zone` for a `TIMESTAMP` table, UTC for an epoch table).

## Later

Open items are tracked in [parity.md](parity.md). The main ones:

- Arbitrary time encoder and decoder functions for text and uuid columns (in progress, see [design_time_encoder.md](design_time_encoder.md)).
- A live Group Replication test, a run of the managed-services checklist on real RDS and Aurora, and the 1.0.0 API freeze.

## Examples

Runnable scripts that create their own schema, show one task each and drop what they created are in
[`examples/`](../examples/README.md): a daily time series, id ranges, adopting an existing table, retention with
an archive schema, and the monitoring queries.
