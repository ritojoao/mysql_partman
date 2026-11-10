# Migrating to mysql_partman

How to bring a table that already exists, and holds rows, under mysql_partman, and
how to come back. Needs version 0.6.0. The reference for every procedure is
[mysql_partman.md](mysql_partman.md); the short recipes are in
[mysql_partman_howto.md](mysql_partman_howto.md).

Pick one of three paths.

| | table state | writes blocked | needs | use when |
|---|---|---|---|---|
| A. in place, `allow_copy` | plain table with rows | for one full table copy | nothing else | small table, or a maintenance window |
| B. new table, `partition_data_proc`, swap | plain table with rows | a short pause at the swap | disk for a second copy | big table that is mostly inserted into |
| C. adopt | table already partitioned | none | a supported layout | the table is partitioned already, by hand or by another tool |

For a big table that is also updated and deleted from, use an online schema change
tool (gh-ost, pt-online-schema-change, spirit) and then path C; see
[the howto](mysql_partman_howto.md#2-online-with-an-online-schema-change-tool).

## Before any path

1. **Back up**, and try the whole procedure on a copy of the table first.
2. **The partition column must be in every unique key**, the primary key included.
   MySQL refuses the partitioning otherwise. Add it to the key first:

   ```sql
   ALTER TABLE app.events DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
   ```

   Note that this makes `id` unique only together with `created_at`. Look for
   duplicates of the other key columns afterwards with `CALL partman.check_unique('app.events')`.
3. **No foreign keys** to or from the table: MySQL cannot partition such a table.
4. **Check the column**: `DATETIME`, `DATE`, `TIMESTAMP`, an integer id, an integer
   epoch (option `epoch`) or a `BINARY(16)` UUIDv7 (option `uuid`, experimental). A
   signed `INT` epoch in seconds is refused: its values stop in 2038, widen it to
   `INT UNSIGNED` or `BIGINT` first.
5. **Look at the data**: `SELECT MIN(created_at), MAX(created_at) FROM app.events`.
   Partitions are created from the oldest row to `premake` intervals past the newest
   one. One partition per interval, at most 8191: a table with ten years of rows and a
   daily interval does not fit, use a month.
6. Decide the interval and `premake`. Rows older than `start_partition` (when given)
   land in the first partition.

## A. In place, with `allow_copy`

One `ALTER TABLE ... PARTITION BY`, which copies the whole table and blocks writes
for as long as that takes. Reads continue on the old data until it finishes.

```sql
CALL partman.create_partition('app.events', 'created_at', '1 month',
     '{"allow_copy": true, "premake": 4}');
```

- Without `allow_copy` a table with rows is refused (`partman: table is not empty`)
  and nothing changes.
- The first partition is the one of the oldest row, or `start_partition` when given.
  The last is `premake` intervals past the newest row (or past today, whichever is
  later), so rows in the future still land in a real partition, not in `pmax`.
- More than 8191 partitions is refused before anything is altered
  (`partman: more than 8191 partitions would be created`).
- The statement is logged once, as `create_parent` with the `ALTER TABLE`; a very long
  one is truncated in `part_log.statement` (the table itself gets all partitions).
- Option `pmax` false and `list` also work with `allow_copy`.

Check:

```sql
CALL partman.show_partitions('app.events', 'ASC');
SELECT table_name, partitions, premade, premake, pmax_rows FROM partman.status WHERE table_name = 'events';
CALL partman.check_default(0);   -- nothing in pmax
```

## B. New table, `partition_data_proc`, swap

Copies in short transactions, so the old table stays fully usable while the copy
runs. The recipe was run end to end on MySQL 8.0.39.

```sql
-- 1. the new table: same columns, the partition column in the keys
CREATE TABLE app.events_new LIKE app.events;
ALTER TABLE app.events_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);

-- 2. partition it while it is empty (instant), from the day of the oldest row
CALL partman.create_partition('app.events_new', 'created_at', '1 month',
     '{"start_partition": "2020-01-01", "premake": 4}');

-- 3. copy in batches
CALL partman.partition_data_proc('app.events_new', 'app.events',
     '{"batch_size": 5000, "sleep": 1}');
```

What the copy does:

- Rows are read from `app.events` in primary key order, a composite key included, with
  `WHERE key > last key ... LIMIT batch_size`: a batch costs the same at the start and
  at the end. The primary key of the source cannot hold BINARY, FLOAT, ENUM or SET
  columns.
- The columns of both tables must be the same (names; order does not matter).
- Before each batch the partitions it needs are created, so nothing lands in `pmax`.
- Each batch is one transaction. A failed batch is rolled back, the position is kept.
  `partman.part_config.partition_data_position` holds the last key; the flag
  `partition_data_in_progress` is 1 until the run finishes. Run the same call again to
  resume: `partman: ...` errors say what to fix.
- `"batches": N` stops after N batches (useful in a schedule of small windows),
  `"sleep": S` waits S seconds after each batch to let replicas catch up, and
  `"lock_wait_timeout"` bounds how long a batch waits for locks.
- Scheduled maintenance skips the new table until the copy has finished.
- `"delete_source": true` deletes each batch from the source in the same transaction.
  Use it only when the source is not read meanwhile: the rows move, they are not copied.
- `"order": "DESC"` copies by decreasing primary key, so the newest rows (highest keys) arrive first; the default
  `"ASC"` starts with the oldest. A resumed run must use the same order.

When the copy has finished, catch up with what arrived and swap, in a short pause:

```sql
-- 4. the tail, then the swap
SELECT MAX(id) INTO @copied FROM app.events_new;
LOCK TABLES app.events WRITE, app.events_new WRITE;
INSERT INTO app.events_new SELECT * FROM app.events WHERE id > @copied;
RENAME TABLE app.events TO app.events_old, app.events_new TO app.events;
UNLOCK TABLES;

-- 5. tell mysql_partman the table has its final name
UPDATE partman.part_config SET table_name = 'events'
 WHERE table_schema = 'app' AND table_name = 'events_new';
```

The tail is a plain `INSERT ... SELECT` because a finished `partition_data_proc`
starts again from the first row of the source, and rows that are already in the new
table fail with a duplicate key. The tail needs a column that grows (here `id`). For a
table without one, stop the writers during the whole copy or use path A.

Rows that the application updated or deleted in the old table during the copy are not
carried over. If the table sees updates, use an online schema change tool.

Check, then drop the old table once the application has run on the new one:

```sql
SELECT (SELECT COUNT(*) FROM app.events) = (SELECT COUNT(*) FROM app.events_old) AS same_count;
CALL partman.check_default(0);
-- later
DROP TABLE app.events_old;
```

Rollback before the drop: `RENAME TABLE app.events TO app.events_new, app.events_old TO app.events;`
and `CALL partman.config_cleanup('app.events_new')`.

## C. Adopt a table that is already partitioned

```sql
CALL partman.create_partition('app.metrics', 'day', '1 month', NULL);
```

mysql_partman reads the layout from the data dictionary, so existing partition names
are kept and new ones follow its scheme. Supported layouts: `RANGE COLUMNS(col)` ending
in `pmax VALUES LESS THAN (MAXVALUE)`; `RANGE (UNIX_TIMESTAMP(col))`, `RANGE (TO_DAYS(col))`,
`RANGE (TO_SECONDS(col))`, `RANGE (YEAR(col))`; `RANGE COLUMNS` on an integer epoch (option
`epoch`); `LIST COLUMNS` with one id per partition (option `list`); and layouts without
`pmax` (option `"pmax": false`). A layout that does not fit is refused with a message
and nothing is registered.

Before adopting, run a dry run of maintenance and compare it with what the old tool
would do (`CALL partman.run_maintenance_table('app.metrics', NULL, TRUE)`), then
adopt and let the first real run create the partitions.

### Rows waiting in pmax

An adopted or neglected table can have rows in `pmax`. Maintenance repairs up to
`pmax_repair_max_rows` of them by itself; for more, run, in a quiet window:

```sql
CALL partman.partition_data_proc('app.metrics', NULL, '{"batch_size": 50000}');
```

It creates the partitions for the rows in `pmax` in slices of `batch_size` rows, one
REORGANIZE per slice, until `pmax` is empty. A smaller `batch_size` makes shorter
locks. It can be stopped with `"batches": N` and resumed by calling it again.

## Coming from another tool

### yahoo/mysql_partition_manager

The project was archived in 2020. Its tables and schedule are its own, mysql_partman
does not read them. Steps:

1. Disable its scheduler (event or cron) so that the two do not manage the table.
2. Adopt the table (path C). Existing partition names stay, whatever the old scheme.
3. Compare `CALL partman.show_partitions(...)` with what the old tool had, and set
   `premake`, `retention` and `retention_keep_table` to match.
4. Run a dry run, then enable `run_maintenance()` (the hourly event does it).
5. When satisfied, remove the old tool's objects.

### Zabbix partitioning scripts

Zabbix documents partitioning of `history*` and `trends*` with a stored procedure that
creates and drops partitions on `RANGE (clock)`, with `clock` an `INT`, and no `pmax`.
Neither is adopted as it is:

- `RANGE (clock)` is refused (`table must be partitioned by RANGE COLUMNS(clock) or RANGE
  (TO_DAYS|TO_SECONDS|YEAR|UNIX_TIMESTAMP(clock)), found RANGE`). Change the partitioning
  to `RANGE COLUMNS(clock)` with the same bounds (a blocking rebuild; on a big history
  table use path B instead, copying into a new table).
- A signed `INT` column is refused for epoch seconds because its values end in 2038.
  Make it `INT UNSIGNED` (the bounds up to 2100 fit) or `BIGINT`, in the same rebuild.

After that:

```sql
CALL partman.create_partition('zabbix.history', 'clock', '1 day',
     '{"epoch": "seconds", "pmax": false, "premake": 7, "retention": "30 day", "retention_keep_table": false}');
```

`"pmax": false` keeps the layout without a catch-all partition that Zabbix tables
have; the layout is then grown with `ADD PARTITION`, so keep maintenance running ahead
of the data (an insert past the last partition fails). Disable the Zabbix housekeeper
for those tables (Administration, Housekeeping, partitioning in use) and the old
stored procedure and its event or cron job.

## Going back

```sql
-- stop managing, keep the partitions
CALL partman.config_cleanup('app.events');

-- a plain table again, one blocking copy
CALL partman.undo_partition('app.events', 0);

-- a plain table again, in batches, into a table you created
CREATE TABLE app.events_plain LIKE app.events;
ALTER TABLE app.events_plain REMOVE PARTITIONING;
CALL partman.undo_partition_proc('app.events', 'app.events_plain', '{"batch_size": 5000}');
```

`undo_partition_proc` moves the rows partition by partition, oldest first, in primary
key order, deleting each batch from the partition in the same transaction, and drops
each partition when it is empty. At the end the empty table gets `REMOVE PARTITIONING`
and its `part_config` row is deleted. Stop the writers first: a row that arrives in a
partition that is already empty makes the final check stop (`partman: rows arrived while
moving`) and keeps the table. A run that is stopped (`"batches"`) or fails keeps
`undo_in_progress` and is resumed by calling it again; maintenance skips the table
meanwhile. `"keep_partitions": true` leaves the empty table partitioned and only
unmanages it. With a NULL target, `undo_partition_proc` accepts only an empty table.
