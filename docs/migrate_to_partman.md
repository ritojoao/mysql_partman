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

When the copy has finished, catch up with what arrived and swap. Do the swap with one `RENAME TABLE` and no
`LOCK TABLES`, and raise the `AUTO_INCREMENT` counter of the new table first:

```sql
-- 4. the counter, the swap, the tail
SELECT MAX(id) INTO @copied FROM app.events_new;

-- 4a. raise the counter of the new table beyond any id the old one can hand out before the RENAME
SELECT AUTO_INCREMENT + 100000 INTO @c FROM information_schema.TABLES
 WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'events';
SET @s = CONCAT('ALTER TABLE app.events_new AUTO_INCREMENT = ', @c);
PREPARE p FROM @s; EXECUTE p; DEALLOCATE PREPARE p;

-- 4b. one RENAME: the three names trade places at once
RENAME TABLE app.events TO app.events_old, app.events_new TO app.events;

-- 4c. the tail: what the old table took after the last copied id
INSERT INTO app.events SELECT * FROM app.events_old WHERE id > @copied;

-- 5. tell mysql_partman the table has its final name
UPDATE partman.part_config SET table_name = 'events'
 WHERE table_schema = 'app' AND table_name = 'events_new';
```

Why it is written this way (each point is pinned by a test):

- **The swap is atomic.** Readers that query `app.events` in a loop while another session swaps the two tables many times
  never get "table doesn't exist" and always see a whole table (`tests/shell/test-conv-rename-atomic.sh`).
- **No `LOCK TABLES`.** `LOCK TABLES ... WRITE` followed by `RENAME TABLE` is refused on MariaDB 11.4 with
  `ERROR 1192 (HY000): Can't execute the given command because you have active locked tables or an active transaction`;
  MySQL 8.4 accepts it (`tests/pending/test-conv-mariadb-lock-tables-rename.sql`). On MySQL you can still lock both
  tables, run the tail, `RENAME TABLE`, `UNLOCK TABLES`; writers wait and then write to the new table. The sequence above
  needs no lock and works on both servers. With either one, every row the application acknowledged is in the final
  table exactly once (`tests/shell/test-conv-concurrent-writes.sh`, cases A and B).
- **The counter.** The new table's `AUTO_INCREMENT` follows its own highest id, not the old table's counter. If the
  application writes to the new table before the tail has run, the new table can hand out ids that the tail then
  copies in. A primary key such as `(id, created_at)` does not refuse the repeat, because the same id with another
  `created_at` is no duplicate for it: the id ends up twice in the table, with no error (`test-conv-concurrent-writes.sh`,
  case C). Raising the counter before the `RENAME` avoids it (case B). The same applies to ids the old table already
  handed out and the application deleted: they sit in logs and queues, and the new table must not reuse them. The copy
  moves the counter past the highest id it copied (`tests/test-conv-autoincrement.sql`); the old counter is not carried
  over: the new counter follows its own highest id (`tests/pending/test-conv-autoincrement-old-counter.sql`), so raise it as shown.
- **Rows the application writes after the swap** go to the partitioned table and are not in `app.events_old`.

The tail is a plain `INSERT ... SELECT` because a finished `partition_data_proc`
starts again from the first row of the source, and rows that are already in the new
table fail with a duplicate key. The tail needs a column that grows (here `id`). For a
table without one, stop the writers during the whole copy or use path A.

Rows that the application updated or deleted in the old table during the copy are not
carried over. If the table sees updates, use an online schema change tool.

What the swap does to the objects around the table (`tests/test-conv-grants-views-triggers.sql`):

| Object | After `RENAME TABLE t TO t_old, t_new TO t` |
|---|---|
| table grants | follow the name: they now act on the new table |
| views | follow the name and keep working |
| triggers | stay with `t_old`: recreate them on the new table |
| foreign keys of other tables that point at it | stay with `t_old`; a partitioned table cannot be the target of a foreign key, so re-point or drop them |
| a table with its own foreign keys | cannot be partitioned in the first place |

A transaction that stays open on `app.events` holds a metadata lock and blocks the `RENAME`. With a short
`lock_wait_timeout` the `RENAME` aborts with error 1205, both tables keep their names and contents, and the same
`RENAME` works once the transaction has ended (`tests/shell/test-conv-rename-atomic.sh`). Set `SET SESSION lock_wait_timeout = 5;`
for the swap and retry, instead of letting it queue behind a long transaction and block every query on the table.

Check, then drop the old table once the application has run on the new one:

```sql
SELECT (SELECT COUNT(*) FROM app.events) = (SELECT COUNT(*) FROM app.events_old) AS same_count;
CALL partman.check_default(0);
-- later
DROP TABLE app.events_old;
```

Rollback before the drop. After step 5 the `part_config` row is named `events`, so undo both the names and the row:

```sql
RENAME TABLE app.events TO app.events_new, app.events_old TO app.events;
-- the row says "events", which is a plain table again; move it back, then the cleanup finds it
UPDATE partman.part_config SET table_name = 'events_new'
 WHERE table_schema = 'app' AND table_name = 'events';
CALL partman.config_cleanup('app.events_new');
```

Calling `config_cleanup('app.events_new')` while the row is still named `events` fails with `partman: not managed:
app.events_new`. If you do not move the row back, call `config_cleanup` with the name the row holds. In the meantime
maintenance on that row logs an `unexpected layout` error and changes nothing. Rows written to the partitioned table after
the swap stay in it until you copy them back (`tests/test-conv-rollback.sql`).

### Day D in one call (1.1.0)

`convert_verify` and `convert_cutover` automate the checks and the swap of the recipe above. The copy up to D-1 is
still `partition_data_proc` (the call can be repeated: a second run over a finished copy copies only the new rows).

```sql
-- any time before day D, while the source takes writes: compare what is already copied
CALL partman.convert_verify('app.events', 'app.events_new',
                            '{"where": "created_at < ''2026-11-14''"}');

-- day D: look at the plan, then run it
CALL partman.convert_cutover('app.events', 'app.events_new', '{"dry_run": true}');
CALL partman.convert_cutover('app.events', 'app.events_new', NULL);

-- the way back, with the same two names
CALL partman.convert_cutover('app.events', 'app.events_new', '{"rollback": true}');
```

Rollback copies the rows inserted into the partitioned table. Updates and deletes made on it are not copied back:
deleted rows reappear, and the call reports the difference as an error. `<t>_new` keeps the partitioned data.

`convert_cutover` validates (foreign keys, columns, primary key, the old name), raises the `AUTO_INCREMENT` of the new
table, swaps the names with one atomic `RENAME TABLE` (no `LOCK TABLES`, so it also works on MariaDB), copies the rows
of the old table that the new table did not hold, verifies count and checksum, and renames the `part_config` row. The old
table stays as `events_old`; dropping it is yours. If a transaction holds a metadata lock on the table the `RENAME`
waits `lock_wait_timeout` seconds and then stops with both names as they were. Options and refusals:
[mysql_partman.md](mysql_partman.md#convert_cutover), [log_and_errors.md](log_and_errors.md#convert_cutover).

## Online with gh-ost or pt-online-schema-change

For a big table that is also updated and deleted from. mysql_partman does not run the tool; `dry_run`
prints the command lines, you run them.

1. Ask for the statement, with the options you will use later (`dry_run` changes nothing, even on a table with rows):

   ```sql
   CALL partman.create_partition('app.events', 'created_at', '1 day', '{"premake": 4, "dry_run": true}');
   ```

   The result has `alter_sql`, `partition_clause`, `gh_ost`, `pt_osc` and `spirit` (the last is NULL on MariaDB).
2. Edit the `gh_ost`, `pt_osc` or `spirit` line (connection options, the tool's safety flags; names and clause are already single-quoted for a POSIX shell, and a name with a comma gives no `pt_osc` line and a `note`) and run it on a copy first, then on the table.
3. Adopt the table. The same call without `dry_run` finds the table partitioned the way it would have been
   created and registers it; no `allow_copy` is needed because nothing is copied:

   ```sql
   CALL partman.create_partition('app.events', 'created_at', '1 day', '{"premake": 4}');
   ```
4. Check:

   ```sql
   CALL partman.show_partitions('app.events', 'ASC');
   ```

Tool caveats on partitioned tables (facts from the tools' own documentation; none of this is exercised by CI, so test on a copy):

| Topic | pt-online-schema-change | gh-ost |
|---|---|---|
| How changes are kept in step | triggers on the original table | reads the binary log (needs row-based binlog on the server it reads) |
| Foreign keys | partitioned tables cannot have any, so its foreign key options do not apply | not supported at all |
| Triggers on the table | check the tool docs for your version | not supported |
| Disk | needs room for a full second copy of the table | same |
| Swap | `RENAME TABLE`, needs a metadata lock | cut-over also needs a metadata lock |
| Partitions added or dropped by maintenance during the copy | not copied to the shadow table (see [replication.md](replication.md#online-schema-change-tools)) | same |

Set `automatic_maintenance = 0` while the tool runs ([concurrency.md](concurrency.md#online-schema-change-tools)).

**The gh-ost, pt-online-schema-change and spirit lines are not exercised by CI. gh-ost has limits with partitioned tables and with foreign keys; check the tool docs and test on a copy first.**
Reference: [dry_run](mysql_partman.md#dry_run-and-online-schema-change-command-lines).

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

- `RANGE (clock)` is refused (`found RANGE; need RANGE COLUMNS(clock) or RANGE
  (TO_DAYS|TO_SECONDS|YEAR|UNIX_TIMESTAMP)`). Change the partitioning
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

## From hand-rolled partitions (procedure plus EVENT, blog scripts)

Many shops partition by hand: a stored procedure that runs `ALTER TABLE ... REORGANIZE
PARTITION` or `ADD PARTITION`, called from an `EVENT`, often copied from the Rick James
or Percona blog posts. The partitions have names like `p_2026_11` or `p20261110` and the
table is often `RANGE (TO_DAYS(dt))`. Such a table is already partitioned, so this is
path C: no data moves and writes are not blocked.

### Inventory

What the table is partitioned by, and where the bounds end:

```sql
SELECT PARTITION_METHOD, PARTITION_EXPRESSION, COUNT(*) AS partitions,
       MAX(SUBPARTITION_METHOD) AS subpartition_method
  FROM information_schema.PARTITIONS
 WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'events' AND PARTITION_NAME IS NOT NULL
 GROUP BY PARTITION_METHOD, PARTITION_EXPRESSION;

SELECT PARTITION_ORDINAL_POSITION, PARTITION_NAME, PARTITION_DESCRIPTION, TABLE_ROWS
  FROM information_schema.PARTITIONS
 WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'events' AND PARTITION_NAME IS NOT NULL
   AND (SUBPARTITION_ORDINAL_POSITION IS NULL OR SUBPARTITION_ORDINAL_POSITION = 1)
 ORDER BY PARTITION_ORDINAL_POSITION;
```

The old job: the event that fires it and the routine it calls.

```sql
SELECT EVENT_SCHEMA, EVENT_NAME, STATUS, INTERVAL_VALUE, INTERVAL_FIELD, EVENT_DEFINITION
  FROM information_schema.EVENTS
 WHERE EVENT_DEFINITION LIKE '%PARTITION%' OR EVENT_DEFINITION LIKE '%CALL %';

SELECT ROUTINE_SCHEMA, ROUTINE_NAME, ROUTINE_TYPE
  FROM information_schema.ROUTINES
 WHERE ROUTINE_DEFINITION LIKE '%PARTITION%';
```

Note the interval it uses (a day, a month), how many partitions it keeps ahead, and
whether it drops old ones. Those become `partition_interval`, `premake` and `retention`.

### Supported shapes

Adoption reads the expression from the data dictionary and picks the method from it.

| hand-rolled layout | method | interval | notes |
|---|---|---|---|
| `RANGE (TO_DAYS(dt))`, `dt` DATE or DATETIME | `range_to_days` | a day or longer | `'1 hour'` is refused |
| `RANGE (UNIX_TIMESTAMP(ts))`, `ts` TIMESTAMP | `range_unix_timestamp` | any | `FLOOR(UNIX_TIMESTAMP(ts))` is read the same way |
| `RANGE COLUMNS(dt)`, DATE or DATETIME | `range_columns` | any | |
| `RANGE (YEAR(dt))` | `range_year` | years only | `'1 year'`, `'2 year'` |
| `RANGE COLUMNS(id)`, integer | `range_columns` | the id step, e.g. `'1000000'` | pass the column as `id` |
| `RANGE (TO_SECONDS(dt))` | `range_to_seconds` | any | |

The method is chosen by the layout; you only pass the column, the interval and the
options. A layout that does not fit is refused, and nothing is registered. The messages,
and what to do:

- `found <method>; need RANGE COLUMNS(<col>) or RANGE (TO_DAYS|TO_SECONDS|YEAR|UNIX_TIMESTAMP)`:
  the expression is something else, such as `RANGE (id)`, `RANGE (MONTH(dt))`,
  `RANGE (TO_DAYS(dt) DIV 7)`, `HASH` or `KEY`. Rebuild with `RANGE COLUMNS` (a blocking
  `ALTER TABLE ... PARTITION BY`, the same as path A), or copy into a new table (path B).
- `a TO_DAYS, TO_SECONDS or YEAR layout needs a DATE or DATETIME column, without option epoch or uuid`:
  the column is a TIMESTAMP, an integer or a text column.
- `a UNIX_TIMESTAMP layout needs a TIMESTAMP column, <col> is <type>`: the column is a
  DATETIME. Use `RANGE COLUMNS(dt)` or `TO_DAYS`.
- `a TIMESTAMP column needs RANGE (UNIX_TIMESTAMP(<col>)), found <method>`: rebuild as above.
- `interval <interval> does not fit a TO_DAYS layout: its bounds are whole days; use a day or longer interval`
- `interval <interval> does not fit a YEAR layout: its bounds are whole years; use an interval of years, e.g. '1 year'`
- `option start_partition cannot be used on a table that is already partitioned`: leave
  `start_partition` out, the first partition stays as it is.
- `sub_partition options are for a new layout; an adopted table keeps the subpartitioning it has`
- `subpartitioning <method> is not supported; HASH and KEY are`
- `a LIST COLUMNS(<col>) table: use option list (id column, one id per partition) to adopt it`
  and `a LIST COLUMNS layout is adopted only when every partition holds exactly one
  integer value, VALUES IN (id)`: a hand-rolled `LIST` with several values per partition is
  not adopted; rebuild it or use `RANGE COLUMNS` on the id.
- `last partition must be pmax (MAXVALUE), after another one; with no pmax partition use option pmax false`
  and `option pmax false: the table has a MAXVALUE partition; drop it first or leave pmax at its default`:
  see the MAXVALUE section below.

### Names stay as they are

The old partitions keep `p_2026_11`, `p20261110` or whatever they are called. New ones
get mysql_partman's names (`p20261110`, `p202611`, see the reference). That is cosmetic:
maintenance reads the bounds from the data dictionary and never parses a name, so a
table with mixed names works. Retention, `show_partitions` and `partition_gap_fill` go by
bounds as well.

If you want the new names to match the old ones, the option `datetime_string` (0.7.0)
sets the date part of the names of the partitions created from then on, for example
`'%Y_%m'` on a month interval gives `p2026_11`. It renames nothing that exists. See
`datetime_string` in the [reference](mysql_partman.md#create_partition) for the allowed
tokens.
### Gaps and overlaps

A RANGE table cannot overlap or have holes between partitions. What hand-rolled jobs do
produce is one partition that spans several intervals: the job skipped a few days (or the
event was disabled for a week) and the next run created a single wide partition, or the
catch-all was reorganized into one big piece. Adoption leaves those as they are.
`CALL partman.partition_gap_fill('app.events', 1)` lists the `REORGANIZE PARTITION`
statements that split every such partition into interval-sized pieces; run it with 0
(dry run off) in a quiet window. See [partition_gap_fill](mysql_partman.md#partition_gap_fill)
for what it refuses (a partition with more than `pmax_repair_max_rows` rows, for example).

### MAXVALUE partition

Hand-rolled tables often end in `pmax VALUES LESS THAN MAXVALUE` (or `p_future`). With
the default (`pmax` true) adoption needs the last partition to be named `pmax`, with
`MAXVALUE` as its bound, and at least one partition before it. It keeps that partition
and puts every new partition in front of it with `REORGANIZE PARTITION`, as it does for
a table it created. If the catch-all has another name, or the table has none, the
messages above say so: `last partition must be pmax (MAXVALUE), after another one; ...`.
Then either rename it with `ALTER TABLE ... REORGANIZE PARTITION`, or, for a table
without a catch-all, adopt with `"pmax": false`, and keep maintenance running ahead of the
data, because an insert past the last partition fails. The reverse also fails:
`"pmax": false` on a table with a MAXVALUE partition says to drop it or leave `pmax` at its
default. Rows that sit in `pmax` are covered by [Rows waiting in pmax](#rows-waiting-in-pmax);
`CALL partman.check_default(0)` counts them.

### Cut-over steps

1. Disable the old event, so that two jobs do not manage the table. Keep it defined:
   `ALTER EVENT app.ev_partitions DISABLE;`
2. Adopt the table with the method that matches its layout, the interval of the old job
   and the options you took from the inventory:

   ```sql
   CALL partman.create_partition('app.events', 'created_at', '1 day',
        '{"premake": 7, "retention": "90 day", "retention_keep_table": false}');
   ```

   `retention_keep_table` is 1 unless you set it: with `retention` set and no `false`,
   expired partitions are exchanged into standalone tables, not dropped.
   Adoption calls maintenance once, so the partitions ahead are created at once.
3. Check the result:

   ```sql
   CALL partman.show_partitions('app.events', 'ASC');
   SELECT table_name, partitions, premade, premake, pmax_rows_estimate, last_status
     FROM partman.status WHERE table_name = 'events';
   ```

4. Run maintenance once by hand, a dry run first:

   ```sql
   CALL partman.run_maintenance_table('app.events', NULL, TRUE);
   CALL partman.run_maintenance_table('app.events', NULL, FALSE);
   ```

5. After a few days, when `status` shows `premade` at `premake` and `last_status` is
   `ok`, drop the old event and procedure: `DROP EVENT app.ev_partitions;`
   `DROP PROCEDURE app.sp_partitions;`.

To go back, re-enable the old event (`ALTER EVENT app.ev_partitions ENABLE;`) and stop
managing the table with `CALL partman.config_cleanup('app.events')`, which deletes the
`part_config` row and leaves the table, its partitions and its data as they are (see
[Going back](#going-back)). Do this before the old job runs again, so that the two never
manage the table together.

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
key order, deleting each batch from the partition in the same transaction. No
partition is dropped on the way. At the end the empty table gets `REMOVE PARTITIONING`
and its `part_config` row is deleted, so the disk space is freed at the end. Stop the writers first: the table is
checked before and after `REMOVE PARTITIONING`, and a late row stops the run (`partman: rows arrived while
moving`). The row and `part_config` are kept, and the table may already be unpartitioned. A run that is stopped (`"batches"`) or fails keeps
`undo_in_progress` and is resumed by calling it again; maintenance skips the table
meanwhile. `"keep_partitions": true` leaves the empty table partitioned and only
unmanages it. With a NULL target, `undo_partition_proc` accepts only an empty table.
