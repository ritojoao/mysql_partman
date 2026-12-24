# part_log and error reference

What mysql_partman writes to `partman.part_log` and every error it raises to the caller. The tables are
built from the routines under `sql/procedures/`. For views and alert rules see [monitoring.md](monitoring.md).
Describes version 1.3.0.

- [How rows are written](#how-rows-are-written)
- [part_log actions and statuses](#part_log-actions-and-statuses)
- [Alerts and what to do](#alerts-and-what-to-do)
- [Errors raised to the caller](#errors-raised-to-the-caller)
- [Queries](#queries)

## How rows are written

Two internal procedures write every row. `_log` inserts one row. `_exec` runs one DDL statement and logs
each attempt: `dry_run` when nothing is run, `ok` on success, `retry` when the statement hit a lock wait
timeout (error 1205) or a deadlock (1213) and tries again after `lock_retry_sleep` seconds (at most
`lock_retries` times), `error` for any other failure or when the retries are used up.

Columns: `id`, `logged_at`, `config_id`, `table_schema`, `table_name`, `action`, `status`, `statement`,
`message`, `run_id`.

- `statement` holds the DDL that was run (or would be run, for `dry_run`), cut at 16000 characters. It is
  `NULL` for rows that report a decision rather than a statement.
- `config_id`, `table_schema` and `table_name` are `NULL` for a row that belongs to no table (a skipped or
  contended run).
- `run_id` is set only for rows written inside `run_maintenance` or `run_maintenance_proc`; calls of the
  manual procedures (`create_parent`, `drop_partition_*`, `partition_data_proc` and so on) leave it `NULL`.
  One call of `run_maintenance` gets one `run_id`; rows of a dry run carry it too. The result set of a dry run lists the `dry_run`, `error` and `alert` rows of that run, so a table that will do nothing shows why.
- `logged_at` has millisecond precision and is written in the time zone of the caller.
- A run over every table or every table of a schema (`run_maintenance_schema`; not a dry run, and not
  `run_maintenance_table`) ends by deleting the oldest `part_log` rows beyond
  `log_retention_days` (a whole number from 0 to 36500, at most 10000 rows per run; 0 keeps
  everything). A value that is negative or not a number keeps everything and writes one `alert`
  row. A failed purge does not fail the run; it writes one `alert` row (see below).

## part_log actions and statuses

`dry_run`, `ok`, `retry` and `error` marked "via `_exec`" are written once per attempt of one DDL statement.
A cell with "yes" in the status columns means the action can be written with that status.

| action | dry_run | ok | retry | error | alert | skip | skipped | written by | meaning |
|---|---|---|---|---|---|---|---|---|---|
| `create_parent` | yes | yes | yes | yes | | | | `_create_partition` (via `create_parent`) | the `ALTER TABLE ... PARTITION BY` that partitions the table (via `_exec`); `ok` with the message `adopted existing partition layout` when an already partitioned table is taken over without DDL; `dry_run` with `table would be adopted; no ALTER needed` |
| `create_partition` | | yes | yes | yes | | | | `_create_until` (via `create_partition_time`, `create_partition_id`) | a `REORGANIZE PARTITION` that adds partitions up to a value, run by hand (via `_exec`) |
| `premake` | yes | yes | yes | yes | yes | | | `_maintain_core` | partitions added ahead of the data by a maintenance run (via `_exec`); `alert` when the run refuses to create them (see below) |
| `retention` | yes | yes | yes | yes | yes | | | `_retention_apply` (maintenance and `drop_partition_*`) | `DROP PARTITION`, or `EXCHANGE PARTITION` into an archive table plus the statements around it (via `_exec`); `error` rows without a statement for a retention that cannot run; `alert` when retention is skipped |
| `check_pmax` | | | | | yes | | | `_maintain_core` | rows found in the catch-all partition `pmax` |
| `analyze` | yes | yes | yes | yes | | | | `_maintain_core` (option analyze of a run), `run_analyze`, `partition_data_proc` (option `analyze`) | `ANALYZE PARTITION` after a run, or `ANALYZE TABLE` from `run_analyze` or at the end of a finished `partition_data_proc` (via `_exec`; a failure there is an `error` row and does not fail the move); `error` without a statement when the table to analyze does not exist |
| `gap_fill` | yes | yes | yes | yes | yes | | | `partition_gap_fill` | a `REORGANIZE PARTITION` that splits a wide partition into pieces (via `_exec`); `alert` when a gap is refused |
| `partition_data` | | yes | yes | yes | | | | `partition_data_proc`, `partition_data_async`, `partition_data_async_cancel`, `_async_worker` | progress of a pmax drain or a copy from a source table: slices, resume and end of run (`ok`; a run stopped by the load options ends with `paused: <status> <value> > <limit> for <n> s, run stopped`; with the throttle flag on, the part after `paused: ` is `throttled: <reason>`, or `throttled: the throttle flag cannot be read` when the flag read fails); the staging statements (via `_exec`); `error` for a batch that failed and was rolled back; the async queue: `async job <n> queued`, `async job <n> run started`, `async job <n> run stopped early, pending`, `async job <n> done`, `async job <n> cancelled (was <status>)` (`ok`) and `async job <n> failed: <server message>` (`error`) |
| `undo` | | yes | yes | yes | | | | `undo_partition`, `undo_partition_proc` | `REMOVE PARTITIONING` or `DROP PARTITION` while undoing (via `_exec`); `ok` rows without a statement for progress, resume and end of run; `error` for a batch that failed and was rolled back |
| `config_cleanup` | | yes | | | | | | `config_cleanup` | the `part_config` row was removed; table and partitions are untouched. Written before the row goes |
| `maintenance` | | | | yes | | yes | yes | `_run_maintenance`, `_maintain_one`, `_maintain_core` | the run or the table as a whole, not one statement; see below |
| `export` | yes | yes | | yes | | | | `export_partition`, `export_pending`, `record_export`, `_export_step` (via `run_maintenance`) | the cold tier (1.1.0): one row per partition exported, with the `INTO OUTFILE` statement; `ok` with `verified: <n> rows to <target>` (`recorded: <n> rows of <partition> as <format> at <target>` from `record_export`); `error` with `<partition> not exported: <reason>` or `<partition> not verified: <reason>` when the count differs or the server refuses (a missing privilege, `secure_file_priv`), and `export failed: errno <n>: <message>` or `cold tier step failed: errno <n>: <message>` for a failure around it; `dry_run` with the statement |
| `export_drop` | yes | yes | yes | yes | yes | | | `_export_warm_drop` (via `run_maintenance`) | `DROP TABLE` of an archive table whose export is `verified` and older than `export_warm_retention` (via `_exec`); `alert` with `archive table <name> not dropped: it has <n> rows, the manifest <m>`, or when `export_warm_retention` is not `'<n> <unit>'` with n of 1 or more or is out of range; `error` with `archive table <name> not dropped, count failed: errno <n>: <message>` |
| `restore` | | yes | | yes | | yes | | `restore_partition` | the cold tier coming back (1.1.0): `ok` with `restored <n> rows into <schema>.<table> from <uri>` and the `LOAD DATA` statement; `skip` when MySQL refuses `LOAD DATA` inside the routine (error 1295): `table <schema>.<table> created empty: run the statement, then restore_partition with verify`, the statement is the one to run; `dry_run` with the statement; `error` with `<partition> not restored: errno <n>: <message>` or `<partition> not restored: table <n>, manifest <m>`, after the table of the call was dropped |
| `convert_verify` | | yes | | yes | | | | `convert_verify` | one row per call: the counts and the checksums of the plain table and of its partitioned copy; `ok` when they are equal, `error` when they differ (whether or not `strict` raised) |
| `convert_cutover` | yes | yes | yes | yes | | | | `convert_cutover` | every step of the swap: the validation, the `ALTER TABLE ... AUTO_INCREMENT`, the `RENAME TABLE`, `tail: <n> rows copied from <old> to <new>`, the verification, the `part_config` row moved (via `_exec` for the statements); `dry_run` with the plan; `error` for a failure, with the state of the names (see the table below) |

Status values, all of them: `ok`, `dry_run`, `retry`, `error`, `alert`, `skip`, `skipped`. Seven statuses,
sixteen actions.

Messages of `maintenance` rows:

| status | message | meaning |
|---|---|---|
| `error` | `errno <n>: <server message>` | a table raised an error during the run; the run goes on with the next table and `maintenance_last_run` of the failed table is set to `NULL` |
| `error` | `unexpected layout: the last partition must be pmax VALUES LESS THAN (MAXVALUE), after at least one other` | a table with `has_pmax = 1` has no `pmax` as last partition |
| `error` | `unexpected layout: the table has no partitions or its last partition is MAXVALUE, but it is configured without pmax (has_pmax = 0)` | the opposite case |
| `skipped` | `server is read only (setting skip_read_only is on); nothing done` | `read_only`, `super_read_only` or `innodb_read_only` is on; no table, no `run_id` |
| `skipped` | `Group Replication member is not PRIMARY (role <role>; setting skip_read_only is on); nothing done` | the server is a Group Replication member that is not the primary |
| `skipped` | `table skipped: session <id> holds a metadata lock on <table> in a transaction open for <n> s (long_trx_threshold <m> s)` | a long transaction would block the DDL; the table gets no premake and no retention in this run |
| `skipped` | `table skipped: partition_data_proc has not finished; run it again to completion` (or `undo_partition_proc`) | an unfinished copy owns the table |
| `skipped` | `table skipped: partition_data_proc or undo_partition_proc is running; will retry on the next run` | a manual or async run holds `partman_data_<id>` right now | nothing; the next scheduled run picks the table up, or check `IS_USED_LOCK('partman_data_<id>')` |
| `skip` | `another maintenance run holds the lock` | `GET_LOCK('partman.maintenance')` was taken; no table, no `run_id` |

`skip` and `skipped` are two different statuses and both exist. `skip` is the contended run, `skipped` is a
table or a whole server that was left alone on purpose.

Other messages by action:

| action | status | message | meaning |
|---|---|---|---|
| any via `_exec` | `retry`, `error` | `attempt <n>, errno <e>: <server message>` | which attempt, and the error the server gave |
| `retention` | `error` | `retention_keep_table = 1 cannot work with subpartitions (EXCHANGE is refused); set it to 0` | archive mode on a subpartitioned table |
| `retention` | `error` | `archive table <table> already exists and holds rows; partition <name> not archived; rename that table` | the archive table and the partition both have rows |
| `retention` | `error` | `archive table <table> waits for a restore; partition <name> not archived; finish the restore with verify, or drop that table` | the archive table has the `[partman:pending]` mark of `restore_partition` |
| `retention` | `alert` | `partition <name> was exported before and came back with other rows; <table> is marked [partman:unexported] and is neither exported nor dropped by partman` | a verified export of this partition exists, its archive table was dropped, and the partition was created again. See `docs/tiered_storage.md` |
| `retention` | `error` | `partition <name> not dropped: rows written after EXCHANGE (or unreadable); move them into <archive>` | rows arrived in the partition after the exchange, or the check could not read it. The partition is kept. Stop writes to expired ranges |
| `partition_data`, `undo` | `error` | `errno <n>: <server message>` of the failed batch | the batch was rolled back; the caller gets `partman: batch failed, rolled back: ` plus the same text cut at 128 characters, the full text is in the `message` column of this row. A `partman: ` error is logged as it is |
| `partition_data` | `ok` | `started: copy from <source>[ in descending key order][, one partition interval per batch][, deleting from the source]`, `started: drain pmax[ through <stage table>]`, `resumed after <n> rows`, `batch <n>: <rows> rows, <total> in total, up to key <key>`, `batch <n>: <rows> rows, <total> in total, interval <partition>` (option `batch_interval`), `batch <n>: <rows> rows staged, ...`, `batch <n>: <rows> rows copied back, ...`, `phase out done: <n> rows staged in <stage table>; copying them back`, `slice <n>: partitions created up to <value>`, `done: <n> rows`, `done: pmax is empty[, <n> rows moved through <stage table>]`, `stopped after <n> batches (option batches); run again to resume` | progress, start, resume and end of a run. Nothing to do; after `stopped after` run the procedure again |
| `undo` | `ok` | `partitioning removed; part_config row kept`, `partitioning removed; removed from part_config`, `started: the table is empty, nothing to move`, `started: move rows into <target>`, `resumed`, `batch <n>: <rows> rows from <partition>, <total> in total`, `done: <n> rows moved in this run; partitions kept` or `partitioning removed`, followed by `; removed from part_config`, `stopped after <n> batches (option batches); run again to resume`, `paused: <status> <value> > <limit> for <n> s, run stopped` (*since 0.9.0*, load limits; `<status>` is `Threads_running`, `history list length` or `applier queue`) | progress and end. Nothing to do; after `stopped after` or `paused:` run `undo_partition_proc` again |
| `maintenance` | `alert` | `part_log purge failed: errno <n>: <server message>` | the `DELETE` that purges old `part_log` rows failed (lock timeout, privilege, read only); the run is not failed, but `part_log` grows until the cause is fixed |
| `config_cleanup` | `ok` | `removed from part_config; table and partitions untouched` | one row per call |

## Alerts and what to do

An `alert` means the run chose not to do something and the table needs a person. It never stops the run.
Alerts are counted by `partman.status.alerts_24h`. Only `error` and `alert` are counted in the 24 hour columns;
`skip` and `skipped` are not.

| action | message starts with | cause | what to do |
|---|---|---|---|
| `check_pmax` | `more than <n> row(s) in pmax (pmax_repair_max_rows); pmax is not reorganized and no partitions are added until it is drained` | `pmax` holds more rows than `pmax_repair_max_rows` | drain it with `partition_data_proc` ([cookbook.md](cookbook.md)), or raise the setting if the rows are legitimate |
| `check_pmax` | `<n> row(s) in pmax, max <column> = <value>; new partitions will be added to cover them` | a few rows landed in `pmax` | nothing to do for the run; the next split moves them. Look at why the data is ahead of the partitions (`premake` too small, bad dates) |
| `premake` | `more than max_partitions_per_run (<n>) partitions needed; nothing created. Check pmax for bad rows or raise the limit.` | the run would have to add more than `max_partitions_per_run` partitions to reach the newest value of the control column plus `premake`, or to cover the rows in `pmax`. A bad row far in the future (a typo date, a huge id) or a long stop of maintenance causes this. Nothing is created and the run goes on | look at `MAX(<control column>)` and the rows in `pmax`; fix or delete a bad row. If the jump is real, raise `max_partitions_per_run` or run `create_partition_time` / `create_partition_id` by hand in smaller steps |
| `premake` | `would exceed 8192 partitions (<current> + <needed>[, <n> subpartitions each]); nothing created: set retention or drop old partitions` | the table has `<current>` partitions and needs `<needed>` more, and (partitions times subpartitions) would pass the MySQL limit of 8192. Nothing is created, so new data falls into `pmax` | lengthen the interval, set a `retention` so old partitions are dropped, or archive. See `partitions_left` in `partman.status` |
| `premake` | `MAX(<column>) = <value> does not parse; premake follows the clock` | the highest value of a text control column is not a time of `text_format` | fix or delete the bad value. Premake goes on from the current time |
| `retention` | `skipped: MAX(<column>) = <value> is more than max_partitions_per_run (<n>) partitions ahead and retention is measured from it. Check pmax for bad rows or raise the limit.` | an id table measures retention from `MAX(control column)`. In the same run `premake` refused that value as too far ahead (see the `premake` alert above), so it may be a bad row, and retention is skipped to avoid dropping good partitions on its account. Time tables are not affected | fix or delete the bad row in `pmax`, or raise `max_partitions_per_run` if the jump is real. Retention runs again on the next run |
| `retention` | `retention_keep_table = 1 needs EXCHANGE PARTITION, which MySQL refuses on a table with columns added or dropped with ALGORITHM=INSTANT (TOTAL_ROW_VERSIONS = <n>). Retention skipped; ...` | the table has instant columns | rebuild the table (`ALTER TABLE ... ENGINE=InnoDB`) or set `retention_keep_table = 0` |
| `gap_fill` | `partition <name> needs <k> pieces, more than max_partitions_per_run (<n>); not split` | the wide partition would be cut into more pieces than `max_partitions_per_run` | raise the setting, or use a longer interval. The partition is left as it is |
| `gap_fill` | `partition <name> not split: the table would exceed 8192 partitions` | the pieces would take the table (times its subpartitions) past the MySQL limit of 8192 | use a longer interval, or drop old partitions first |
| `gap_fill` | `partition <name> holds more than pmax_repair_max_rows (<n>) rows; not split` | `REORGANIZE` copies every row of the partition, and it has more rows than `pmax_repair_max_rows` | raise `pmax_repair_max_rows` if the copy is acceptable, or leave the partition as it is |
| `maintenance` | `partition name does not match its bound: <names>` | *since 1.1.0.* A `time` partition has a name that differs from the name its lower bound gives, for example after a hand made `REORGANIZE PARTITION`. One row per run, up to 400 characters of names; nothing is renamed; not written on a dry run | rename the partition by hand (a `REORGANIZE PARTITION` into the same bounds), or leave it: retention reads the real bounds, never the name |
| `export_drop` | `archive table <name> not dropped: it has <n> rows, the manifest <m>` | the archive table changed after its export was verified | find why the table changed, then `export_partition` with `overwrite` again; the table stays until then |
| `export_drop` | `export_warm_retention must be '<n> <unit>' with n >= 1, got '<value>': no archive table dropped` | the column holds a value the drop cannot read | write it as `'7 days'` or similar, or set NULL |
| `export_drop` | `archive table <name> not dropped: the export lacks its INVISIBLE columns. Make them VISIBLE, remove the old export file and export again` | the file was written without the values of the INVISIBLE columns. The manifest row becomes `failed` | make the columns VISIBLE, remove the old export file, then `export_partition` with `overwrite` |
| `export_drop` | `archive table <name> not dropped: it was archived after the verified export of partition <name>, which does not hold its rows. Rename it, or export it yourself and drop it` | the table has the mark `[partman:unexported]` | see `docs/tiered_storage.md`, "A partition that comes back" |
| `gap_fill` | `partition <name> not split: a piece would take the name of another partition` | a piece would get the name of a partition that already exists in the table | rename or reorganize the other partition by hand, then run `partition_gap_fill` again |
| `gap_fill` | `partition <name> not split: session <n> holds a metadata lock in a long transaction` | a transaction older than `long_trx_threshold` seconds holds a metadata lock on the table (real runs only) | end that transaction, then run `partition_gap_fill` again |

Rows with status `error` need the same attention, from the `statement` and `message` columns. The most
common causes: a lock wait that outlasted the retries (error 1205, see [concurrency.md](concurrency.md)),
an archive table that already holds rows, or `EXCHANGE` refused by MySQL.

## Errors raised to the caller

Every error is SQLSTATE `45000` with the message `partman: <text>`. `_fail` cuts the whole message at 128
characters, so a long message with a variable part can end early. Variable parts are shown as `<name>`.
Messages that carry the text of the failed DDL (`partman: <server message>`) come from the `error` row that
`_exec` just wrote to `part_log`; read the full text there.

Messages that every routine shares are listed first. After them, tables per routine.

### Shared by routines that take a table name

| message | cause | what to do |
|---|---|---|
| `not managed: <table>` | no `part_config` row for the table (`not managed: configuration id <id>` for an internal call by id) | create it with `create_parent`, or check the schema-qualified name and its case |
| `schema <name> is reserved: partman does not work on its tables` | the table is in `mysql`, `sys`, `partman`, `information_schema` or `performance_schema` | use a table of an application schema. Remove an old `part_config` row for such a table with `DELETE FROM partman.part_config` |

Routines that raise this: `run_maintenance`, `run_maintenance_proc`, `check_unique`, `config_cleanup`,
`create_partition_time`, `create_partition_id`, `drop_partition_time`, `drop_partition_id`,
`dump_partitioned_table_definition`, `partition_data_async`, `partition_data_proc`, `partition_gap_fill`, `run_analyze`,
`show_partition_info`, `show_partition_name`, `show_partitions`, `undo_partition`, `undo_partition_proc`.

### create_parent

| message | cause | what to do |
|---|---|---|
| `type must be 'time' or 'id'` | the type argument is neither | pass `time` or `id` |
| `premake must be >= 0` | negative premake | pass zero or more |
| `table must be schema-qualified, e.g. app.events` | no `schema.` in the name | write `schema.table` |
| `table not found: <table>` | the table does not exist | check the name |
| `already managed: <table>` | a `part_config` row exists | use another call or `config_cleanup` first |
| `table must be InnoDB, engine is <engine>` | the table uses another storage engine | `ALTER TABLE ... ENGINE=InnoDB` |
| `column not found: <column>` | the control column is not in the table | check the name |
| `<column> is nullable; the control column must be NOT NULL` | partitioning needs NOT NULL | `ALTER TABLE ... MODIFY ... NOT NULL` |
| `time partitioning needs a DATE or DATETIME column (or TIMESTAMP, integer with epoch, BINARY(16) with uuid)` | wrong column type for `time` | change type or use option `epoch`, `uuid`, `text_format` |
| `id partitioning needs an integer column` | wrong column type for `id` | use an integer column |
| `column type <type> is not supported: use DATE, DATETIME or TIMESTAMP, integer, uuid, or CHAR/VARCHAR text_format` | the control column has a type that is none of the listed ones (for example DECIMAL or BLOB) | pick a control column of a listed type |
| `a DATE column cannot be partitioned by <unit>s; use a DATETIME column` | interval finer than a day on DATE | use a DATETIME column or a day interval |
| `text_format <format> cannot be partitioned by <unit>s; use datetime, compact or iso8601` | text format too coarse for the interval | choose another format |
| `interval <interval> must divide 86400 seconds (one day) evenly` | second interval that does not fit a day | use a divisor of 86400 |
| `interval <interval> must divide 1440 minutes (one day) evenly` | minute interval that does not fit a day | use a divisor of 1440 |
| `invalid <type> interval: <text>` | the interval text cannot be parsed | see [usage.md](usage.md) for the format |
| `table is not empty; option allow_copy accepts one blocking table copy` | the table has rows and would be rebuilt | pass option `allow_copy`, or use `partition_data_proc` |
| `partitioned tables cannot have foreign keys, and this table has or is referenced by one` | MySQL restriction | drop the foreign key |
| `tables partitioned by SYSTEM_TIME (system versioning) are not supported` | the table is partitioned by `SYSTEM_TIME` (MariaDB system versioning) | use a table without system versioning |
| `partition boundary is past the supported DATETIME range` | the first or last boundary is past year 9999 | use a later start or a shorter premake |
| `more than 8191 partitions would be created; use a later start_partition or a longer interval` | from the first partition up to `premake` ahead (plus `pmax`) the layout would pass the MySQL limit of 8192 partitions | pass a later `start_partition`, a longer interval or a smaller `premake` |
| `more than 8192 partitions and subpartitions would be created; use fewer, or a longer interval` | the same, counting every subpartition of every partition | use fewer subpartitions, a later `start_partition`, a longer interval or a smaller `premake` |
| `uuid7 control columns are not supported on this server version` | with option `uuid`: the `BINARY(16)` bounds read back from `information_schema` are not the instants that were written (MySQL and MariaDB both pass), so the partitioning added is removed and the `part_config` row is deleted again. On an adopted table: an existing bound is not a 16-byte value | upgrade the server, or use another control column |
| `A PRIMARY KEY must include all columns in the table's partitioning function` | the primary key lacks the control column or a subpartition column | add the column to the key |
| `A UNIQUE INDEX must include all columns in the table's partitioning function` | a unique index lacks the control column or a subpartition column | add the column to the index, or drop the index |
| `the smallest value of the control column is not a valid time; fix it or pass start_partition` | the lowest value does not decode to a time | fix the value, or pass `start_partition` |
| `the largest value of the control column is not a valid time; fix it` | the highest value does not decode to a time | fix the value |
| `partman: <server message>` | the partitioning `ALTER` failed; the `part_config` row is removed again | read the `error` row in `part_log` |
| `rows do not look like UUID_TO_BIN(UUID(), 1): the time-swapped v1 layout is required` | option `uuid` is `v1` and the lowest or highest existing value does not start with the version digit 1 in the swapped layout | fill the column with `UUID_TO_BIN(UUID(), 1)`, or use `v7` |
| `rows do not look like UUIDv7 text: the version digit 7 is expected at position 15` | the lowest existing value of a text uuid column has no `7` at character 15 | the column must hold UUIDv7 text in lowercase canonical form |

Option checks of `create_parent` (and of the routines that read an options JSON):

| message | cause |
|---|---|
| `options must be a JSON object` | the options argument is not a JSON object, or is not valid JSON (MariaDB does not validate a `JSON` parameter) |
| `unknown option <key>` | a key that does not exist |
| `option <key> must be <on, off, true, false, 1 or 0>` | boolean option with another value |
| `option <key> must be an integer from <min> to <max>[ or null]` | integer option out of range |
| `option dry_run must be true or false` | the value is not a JSON `true` or `false` |
| `option premake must be an integer between <min> and 8000` | premake is not an integer, is below the minimum (0), or is above 8000 |
| `option epoch must be one of none, seconds, milliseconds, microseconds, nanoseconds` | another value, or not a string |
| `option epoch needs an integer column, <column> is <type>` | option `epoch` is set and the control column is not an integer type |
| `option epoch: <unit> needs a wider column than <column type> (value <need>)` | the largest value of that unit for the year 2100 (`<need>`) is bigger than the column type can hold (an unsigned column holds twice as much); use a wider column or a coarser epoch |
| `option text_format must be one of datetime, date, compact, iso8601, yyyymmdd` | another value |
| `option text_format needs a CHAR or VARCHAR column` | option `text_format` is set and the control column is not CHAR or VARCHAR |
| `column is shorter than text_format <format>` | the column is shorter than the format needs: 19 characters for datetime and iso8601, 14 for compact, 10 for date, 8 for yyyymmdd |
| `options text_format, epoch and uuid are exclusive` | two of the three given |
| `options uuid and epoch cannot be used together` | options `uuid` and `epoch` are both set |
| `option uuid must be "v7" or "v1"` | another value, or not a string |
| `uuid v1 is only supported as BINARY(16) from UUID_TO_BIN(UUID(), 1)` | option `uuid` is `v1` on a CHAR or VARCHAR column; text columns take only `v7` |
| `option uuid needs a BINARY(16) column or a CHAR/VARCHAR of 36 characters or more, <column> is <type>` | option `uuid` on a CHAR or VARCHAR column shorter than 36 characters |
| `option uuid needs a BINARY(16) column, <column> is <type>` | option `uuid` on a column that is neither BINARY(16) nor CHAR/VARCHAR |
| `uuid v7 on a text column needs a case-insensitive collation` | the text column uses a `_bin` or `_cs` collation |
| `option list needs an integer control column (id partitioning) and interval 1: one partition per id value` | option `list` is set and the table is not id partitioned, or the interval is not 1 |
| `option pmax cannot be true with option list: a LIST layout has no catch-all partition` | options `list` and `pmax: true` are both given |
| `option start_partition must be a date or datetime string, e.g. '2026-11-01 00:00:00'` | time partitioning: the value is not a string like `YYYY-MM-DD` or `YYYY-MM-DD HH:MM:SS` |
| `option start_partition is not a valid date between 1970-01-01 and 2999-12-31` | the date does not exist (for example 2026-02-30) or is outside that range |
| `option start_partition must be an integer for id partitioning` | id partitioning: the value is not a JSON integer |
| `option start_partition cannot be used on a table that is already partitioned` | an already partitioned table keeps its own layout; the first partition is fixed |
| `option offset_id is only for id partitioning` | option `offset_id` on a time table |
| `option offset_id must be an integer from 0 to <n> (less than the interval)` | the value is not an integer, is negative, or is not smaller than the interval |
| `option date_trunc_interval is only for time partitioning` | option `date_trunc_interval` on an id table |
| `option date_trunc_interval must be one of day, week, month, quarter, year` | another value, or not a string |
| `option date_trunc_interval <unit> is finer than the interval unit <unit>` | the truncation unit is smaller than the interval unit (for example `day` with a `1 month` interval) |
| `option retention must be an interval string, e.g. '90 day'` | time table: the value is not a string |
| `option retention: <text>` | the retention interval failed the interval parser |
| `option retention must be a positive integer for id partitioning` | id table: the value is not a positive integer (a string of digits is accepted) |
| `option retention_schema must be a schema name of 1 to 64 characters` | the value is not a string of 1 to 64 characters |
| `option retention_schema: schema not found: <schema>` | the schema does not exist; create it first |
| `retention_keep_table needs EXCHANGE, which MySQL refuses on subpartitions; use false` | `retention_keep_table` is true on a subpartitioned table (new or adopted) |
| `option maintenance_order must be a 32-bit integer or null` | another value |
| `option sub_partition_method must be "hash" or "key" (the only subpartitioning MySQL has)` | one of the three `sub_partition_*` options is given and the method is missing or another value. All three must be given together |
| `option sub_partition_expr must be a string: an expression for hash, column names for key` | missing, not a string, or not 1 to 255 characters |
| `option sub_partitions must be an integer from 1 to 1024` | missing, not an integer, or out of range |
| `option sub_partition_expr: only column names, numbers, operators and functions are accepted` | a hash expression with characters other than letters, digits, blanks, `_ ( ) , + * / % .` and the backtick and minus signs |
| `option sub_partition_expr: column not found: <column>` | a key column that is not in the table |
| `option partition_data_directory must be an absolute directory path, or null` | the value is not a string of 1 to 255 characters |
| `option datetime_string needs time partitioning` | option `datetime_string` on an id table |
| `option datetime_string must be a string` | the value is not a string |
| `option datetime_string must have 2 to 32 characters` | the string is too short or too long |
| `option datetime_string may only use %Y %m %d %H %i %s and _` | another character or token (the check is case sensitive) |
| `option datetime_string must include %Y` | the pattern has no `%Y` |
| `option time_encoder must be a string schema.function` | the value is not a string |
| `option time_decoder must be a string schema.function` | the value is not a string |
| `options time_encoder and time_decoder go together` | only one of the two is given |
| `options time_encoder, text_format, epoch and uuid are exclusive` | `time_encoder` is combined with one of the others |
| `option time_encoder needs an integer or CHAR/VARCHAR column, <column> is <type>` | the control column has another type |
| `option datetime_string is coarser than the interval: names would repeat` | the pattern lacks a token the interval needs (`%m` for months, `%d` for days, `%H`, `%i`, `%s` for hours, minutes, seconds), so two partitions would get one name |
| `option time_zone needs a DATE or DATETIME control column (a TIMESTAMP table keeps the session zone)` | option `time_zone` with a `TIMESTAMP`, integer, UUID or text control column |
| `option time_zone must be a string of 1 to 64 characters` | the value is not a string, or is empty or too long |
| `unknown time_zone <zone>: use +hh:mm, or a name when the time zone tables are loaded` | the server refuses the zone (a name without the time zone tables, or a typo); nothing is created |

Adopting a table that is already partitioned (`create_parent` on a partitioned table):

| message | cause |
|---|---|
| `sub_partition options are for a new layout; an adopted table keeps the subpartitioning it has` | the `sub_partition_*` options were given for a table that is already partitioned |
| `a table with subpartitions cannot be adopted with options time_encoder and time_decoder` | a custom time layout on a table that has subpartitions |
| `subpartitioning <method> is not supported; HASH and KEY are` | the table uses another subpartitioning method (for example LINEAR HASH) |
| `option list needs a table partitioned by LIST COLUMNS(<column>), found <method>` | option `list` on a table that is partitioned another way |
| `a LIST COLUMNS(<column>) table: use option list (id column, one id per partition) to adopt it` | the table is `LIST COLUMNS` on the control column and option `list` was not given |
| `a LIST COLUMNS layout is adopted only when every partition holds exactly one integer value, VALUES IN (id)` | a partition lists several values or a non-integer, or there is no partition |
| `found <method>; need RANGE COLUMNS(<column>) or RANGE (TO_DAYS\|TO_SECONDS\|YEAR\|UNIX_TIMESTAMP)` | the table is partitioned by another method, or by another column or expression |
| `a TO_DAYS, TO_SECONDS or YEAR layout needs a DATE or DATETIME column, without option epoch or uuid` | a TO_DAYS, TO_SECONDS or YEAR table whose column is not DATE or DATETIME, or with option `epoch` or `uuid` |
| `a UNIX_TIMESTAMP layout needs a TIMESTAMP column, <column> is <type>` | the table is partitioned by `UNIX_TIMESTAMP(<column>)` and the column is not TIMESTAMP |
| `a TIMESTAMP column needs RANGE (UNIX_TIMESTAMP(<column>)), found <method>` | a TIMESTAMP control column on a table not partitioned by `UNIX_TIMESTAMP(<column>)` |
| `interval <interval> does not fit a TO_DAYS layout: its bounds are whole days; use a day or longer interval` | a TO_DAYS table with an interval of seconds, minutes or hours |
| `interval <interval> does not fit a YEAR layout: its bounds are whole years; use an interval of years, e.g. '1 year'` | a YEAR table with an interval that is not in years |
| `last partition must be pmax (MAXVALUE), after another one; with no pmax partition use option pmax false` | pmax is expected (the default) and the last partition is not `pmax VALUES LESS THAN (MAXVALUE)`, or it is the only partition |
| `option pmax false: the table has a MAXVALUE partition; drop it first or leave pmax at its default` | option `pmax: false` and the last partition is `MAXVALUE`, or the table has no partition |
| `existing bounds do not look like UUID text (xxxxxxxx-xxxx-0000-0000-000000000000)` | a uuid text table has a bound that is not a lowercase UUID string |
| `existing bound <text> does not match text_format <format>` | a bound is not a fixed-width, zero-padded string of that format |

### create_partition_time and create_partition_id

| message | cause | what to do |
|---|---|---|
| `table is partitioned by <type>, use create_partition_<type>` | the other routine is the right one | call the one named |
| `the value to create partitions up to is required` | NULL argument | pass a value |
| `unexpected layout: the last partition must be pmax VALUES LESS THAN (MAXVALUE), after another one` | `has_pmax = 1`, but the last partition is not `pmax`, or `pmax` is the only partition | repair the layout by hand, or set `has_pmax` to match the table |
| `unexpected layout: a MAXVALUE partition, but the table is configured without pmax (has_pmax = 0)` | `has_pmax = 0`, but the last partition is `MAXVALUE` | drop the `MAXVALUE` partition, or set `has_pmax` to match the table |
| `partition boundary is past the supported DATETIME range; nothing created` | the value, or a partition boundary on the way to it, is past year 9999 | use an earlier value |
| `<n> partitions needed, more than max_partitions_per_run (<n>); nothing created` | the value asked for needs more new partitions than `max_partitions_per_run` | raise the setting or ask for a nearer value |
| `would exceed 8192 partitions (<current> + <needed>[, <n> subpartitions each]); nothing created` | the table would pass the MySQL limit of 8192 partitions (times subpartitions) | ask for a nearer value, or drop old partitions first |
| `pmax holds more than pmax_repair_max_rows (<n>) rows; drain it first` | the `REORGANIZE` would copy all rows of `pmax`, and there are more than `pmax_repair_max_rows` | drain with `partition_data_proc`, or raise the setting |
| `a maintenance run or another manual call holds the lock partman.maintenance; try again later` | a real run could not take `GET_LOCK('partman.maintenance')` within the table's `lock_wait_timeout` | try again later, or check for a stuck session holding the lock |
| `another partition_data_proc or undo_partition_proc is running for this table` | a real run could not take the table lock `partman_data_<id>` (not raised for the bulk call made by `partition_data_proc` itself) | wait, or check for a dead session |
| `partition_data_proc or undo_partition_proc has not finished on this table` | an unfinished copy owns the table (not raised for the bulk call made by `partition_data_proc` itself) | finish it |
| `partman: <server message>` | the `REORGANIZE` failed after the retries | read the `error` row in `part_log` |
| `session <n> holds a metadata lock on the table in a long transaction` | a transaction older than `long_trx_threshold` seconds holds a metadata lock on the table; no `ALTER` is queued behind it | end that transaction, then call again |
| `<n> partitions kept, call again to resume: <error>` | partitions are added in statements of at most 400 and a later one failed; the earlier ones stay | fix the cause and call again |

### run_maintenance, run_maintenance_proc and the maintenance event

`not managed: <table>` (see above) is raised to the caller. With the setting `raise_on_error` set to `on`, a run
that is not a dry run also raises `maintenance run <id>: <n> table(s) failed` after all tables ran. `<id>` is
the `run_id` of the rows in `part_log`. Errors of a table during the run do not
stop the run: they become a `maintenance` row with status `error` (see the table above). Two internal checks
can still stop one table with `partition boundary is past the supported DATETIME range`; the run records it as
`errno 1644: partman: partition boundary is past the supported DATETIME range` in a `maintenance` row.

### maintenance_event_definition and run_maintenance_schema

`run_maintenance_schema` runs like `run_maintenance` (errors of a table do not stop the run). Its only error is below.
`maintenance_event_definition` raises the others; `<key>` is the offending option.

| routine | message | cause |
|---|---|---|
| `run_maintenance_schema` | `schema must not be NULL` | `p_schema` is NULL; a schema without managed tables is not an error |
| `maintenance_event_definition` | `options must be a JSON object` | `p_options` is JSON but not an object |
| `maintenance_event_definition` | `unknown option <key>` | a key other than `schema`, `name`, `every`, `definer`, `enabled` (case sensitive) |
| `maintenance_event_definition` | `option schema must be a string of 1 to 64 characters` | `schema` is not a string, is empty or is longer than 64 characters |
| `maintenance_event_definition` | `option name must be a non-empty string` | `name` is not a string or is empty |
| `maintenance_event_definition` | `option name is longer than 64 characters` | MySQL event names have at most 64 characters |
| `maintenance_event_definition` | `default event name is longer than 64 characters, set option name` | `run_maintenance_<schema>` is too long; pass `name` |
| `maintenance_event_definition` | `option every must be like 30 MINUTE, 1 HOUR or 2 DAY (1 to 999999)` | not `<n> MINUTE`, `<n> HOUR` or `<n> DAY` with `n` from 1 to 999999 without leading zeros, upper case, one space |
| `maintenance_event_definition` | `option definer must be user@host` | `definer` is not a string, has no `@`, or an empty user or host |
| `maintenance_event_definition` | `option enabled must be true, false, 1 or 0` | `enabled` has another value |

### drop_partition_time and drop_partition_id

| message | cause | what to do |
|---|---|---|
| `table is partitioned by <type>, use drop_partition_<type>` | the other routine is the right one | call the one named |
| `no retention: pass p_retention or configure one` | the call gave no retention and `part_config.retention` is empty | pass `p_retention`, or set a retention |
| `p_keep_table needs EXCHANGE, which MySQL refuses on subpartitions; pass 0` | archive mode asked for on a subpartitioned table | pass 0 to drop the partitions |
| `schema does not exist: <schema>` | the archive schema (`retention_schema`, or the table's own schema) does not exist | create it, or change `retention_schema` |
| `a maintenance run or another manual drop holds the lock partman.maintenance; try again later` | `GET_LOCK('partman.maintenance')` could not be taken within the table's `lock_wait_timeout` | try again later, or check for a stuck session holding the lock |
| `another partition_data_proc or undo_partition_proc is running for this table` | a real run could not take the table lock `partman_data_<id>` | wait, or check for a dead session |
| `partition_data_proc or undo_partition_proc has not finished on this table` | an unfinished copy owns the table | finish it |
| `retention failed: MAX(<column>) is over max_partitions_per_run partitions ahead; check for bad rows` | id table: the highest value is more than `max_partitions_per_run` partitions ahead, so it may be a bad row. Dry runs raise it too | fix or delete the bad row, or raise `max_partitions_per_run` |
| `retention failed: session <n> holds a metadata lock on the table in a long transaction` | real runs only: a transaction older than `long_trx_threshold` seconds holds a metadata lock on the table | end that transaction, then call again |
| `retention failed: INSTANT columns block EXCHANGE; rebuild the table or keep_table 0 (see part_log)` | archive mode on a table with columns added or dropped with `ALGORITHM=INSTANT` | rebuild the table (`ALTER TABLE ... ENGINE=InnoDB`) or pass `keep_table` 0 |
| `retention failed: <message>` | a statement failed; `<message>` is the message of the first `error` row the call wrote (`see part_log` when there is none) | read the `error` rows in `part_log` and fix the cause |

The lock rows apply to real runs only. The in-progress check (`has not finished`) applies to dry runs too.

### drop_partition

Raises the messages of `drop_partition_time` and `drop_partition_id` above (except `table is partitioned by ...`: the type is read from `part_config`), `unknown option <key>` and `not managed: <table>`, and:

| message | cause | what to do |
|---|---|---|
| `option retention must be a string of at most 32 characters` | `retention` is not a string, or is too long | pass a string such as `"90 day"` |
| `option retention_schema must be a string of at most 64 characters` | `retention_schema` is not a string, or is too long | pass a schema name |
| `option keep_table must be true, false, 1 or 0` | another value | pass `true`, `false`, `1` or `0` |
| `option keep_index must be true, false, 1 or 0` | another value | pass `true`, `false`, `1` or `0` |
| `option dry_run must be true, false, 1 or 0` | another value | pass `true`, `false`, `1` or `0` |
| `option reference_timestamp must be a valid datetime, 'YYYY-MM-DD HH:MM:SS'` | not a string in that form, or not a real date | pass for example `"2026-12-31 00:00:00"` |
| `option reference_timestamp is only for time tables` | the table is partitioned by id | leave the key out |

### partition_gap_fill

| message | cause | what to do |
|---|---|---|
| `a maintenance run or another manual call holds the lock partman.maintenance; try again later` | a real run (not a dry run) could not take `GET_LOCK('partman.maintenance')` within the table's `lock_wait_timeout` | try again later, or check for a stuck session holding the lock |
| `another partition_data_proc or undo_partition_proc is running for this table` | a real run could not take the table lock `partman_data_<id>` | wait, or check for a dead session |
| `partition_data_proc or undo_partition_proc has not finished on this table` | an unfinished copy owns the table | finish it |
| `partman: <server message>` | the `REORGANIZE` failed after the retries | read the `error` row in `part_log` |

The lock rows apply to real runs only. The in-progress check (`has not finished`) applies to dry runs too.

### partition_data_proc

| message | cause | what to do |
|---|---|---|
| `batch failed, rolled back: errno <n>: <server message>` | a batch raised an error; it is also logged as `partition_data` `error`; the caller sees the text cut at 128 characters, the full text is in the `message` column of the `part_log` row | fix the cause and run again; the position is kept |
| `option delete_source needs a source table` | option without a source | pass a source table |
| `option order must be 'ASC' or 'DESC'` | option `order` has another value | pass `ASC` or `DESC` |
| `option order DESC needs a source table: pmax is drained from the oldest value, partitions are created upwards` | `DESC` given for a pmax drain | drop the option, or give a source table |
| `option method must be 'reorganize' or 'stage'` | option `method` has another value | pass `reorganize` or `stage` |
| `option method needs a pmax drain (no source table)` | option `method` given together with a source table | drop the option or the source table |
| `option stage_table must be a table name of 1 to 64 characters` | the value is not a string of 1 to 64 characters | pass a valid table name |
| `option stage_table needs a pmax drain with option method stage` | `stage_table` given without `method: stage`, or with a source table | add `method: stage`, or drop the option |
| `option analyze must be true, false, 1 or 0` | option `analyze` has another value | pass `true`, `false`, `1` or `0` |
| `analyze must be 0, 1 or NULL` | the `p_analyze` argument of `run_maintenance` has another value | pass `0`, `1` or `NULL` |
| `p_keep_table must be 0, 1 or NULL` | the `p_keep_table` argument of the drop procedure has another value | pass `0`, `1` or `NULL` |
| `p_keep_index must be 0, 1 or NULL` | the `p_keep_index` argument of the drop procedure has another value | pass `0`, `1` or `NULL` |
| `dry_run must be 0, 1 or NULL` | the `p_dry_run` argument of `run_maintenance_table`, `partition_gap_fill`, `drop_partition_time` or `drop_partition_id` has another value | pass `0`, `1` or `NULL` |
| `exact_count must be 0, 1 or NULL` | the `p_exact_count` argument of `check_default` has another value | pass `0`, `1` or `NULL` |
| `keep_config must be 0, 1 or NULL` | the `p_keep_config` argument of `undo_partition` has another value | pass `0`, `1` or `NULL` |
| `batch size must be at least 1` | the batch size given to the keyset helper of `partition_data_proc` and `undo_partition_proc` is 0, negative or NULL | pass a batch size of 1 or more |
| `option max_threads_running must be an integer from 1 to 2147483647 or null` | option `max_threads_running` is zero, negative, or not an integer | pass a positive integer, or null |
| `option max_history_length must be an integer from 1 to 2147483647 or null` | option `max_history_length` is zero, negative, or not an integer | pass a positive integer, or null |
| `option max_applier_queue must be an integer from 1 to 2147483647 or null` | option `max_applier_queue` is zero, negative, or not an integer | pass a positive integer, or null |
| `option max_wait must be an integer from 0 to 86400` | option `max_wait` is negative, above a day, or not an integer | pass seconds from 0 to 86400 |
| `throttle_set needs a reason` | `throttle_set` called with a NULL, empty or blank reason | say why the flag is set |
| `throttle_set seconds must be from 1 to 31536000 or NULL` | `p_seconds` is zero, negative or above a year | pass seconds from 1 to 31536000, or NULL for no expiry |
| `option batch_interval needs a source table` | `batch_interval` given for a pmax drain | give a source table, or drop the option |
| `option batch_interval does not apply to method stage` | `batch_interval` given with `method` `stage` | drop one of them |
| `option batch_size cannot be combined with option batch_interval: a batch is one partition interval` | both options given | drop `batch_size`, or `batch_interval` |
| `option batch_interval needs a control column of type date, datetime or timestamp, or a table partitioned by id` | a time table with an epoch, text or uuid control column | copy by rows, without `batch_interval` |
| `option batch_interval needs an integer or date control column in the source; copy by rows` | the control column of the source is not an integer or decimal (id tables), or not `DATE`, `DATETIME` or `TIMESTAMP` (time tables). A string column sorts `'10'` before `'5'`, so rows would be left behind | copy by rows, without `batch_interval` |
| `batch_interval needs integer control values in the source, found: <value>` | id table: a source value of the control column is not printed as a whole number (a `DECIMAL` column with decimals, `5.00` included). A dry run does not check the values | copy by rows, without `batch_interval` |
| `batch_interval: control value past the signed BIGINT range, copy by rows: <value>` | id table: the source column is `DECIMAL` or `BIGINT UNSIGNED` and holds a value that a signed `BIGINT` cannot hold. Checked before the copy starts, and again for each interval | before the start: call without `batch_interval`; the row must also fit the control column of the managed table. During a copy (the value arrived later): move that row out of the source, then call again with `batch_interval` |
| `option batch_interval must be true, false, 1 or 0` | option `batch_interval` has another value | pass `true`, `false`, `1` or `0` |
| `no partition with an upper bound holds the value <value>; stopped` | after creating partitions, none holds the next value to move (unexpected layout) | check the partitions of the table with `show_partitions` |
| `an unfinished run copies one partition interval per batch; run it again with option batch_interval` | the stored position was made with `batch_interval` | repeat with the same option |
| `an unfinished run copies batch_size rows per batch; run it again without option batch_interval` | the stored position was made without `batch_interval` | repeat without it |
| `option allow_triggers needs a pmax drain with option method stage` | `allow_triggers` given without `method: stage`, or with a source table | add `method: stage`, or drop the option |
| `undo_partition_proc has not finished on this table` | an unfinished undo owns the table | finish it |
| `source table must be schema-qualified, e.g. app.events` | the source name has no `schema.` | write `schema.table` |
| `source table not found: <table>` | the source table does not exist | check the name |
| `the source table is the managed table itself` | the source is the managed table | give another table |
| `the table has no pmax partition (has_pmax = 0); there is nothing to drain` | a pmax drain on a table without `pmax` (also raised by `partition_data_async`) | nothing to do, or pass a source table to copy rows in |
| `another partition_data_proc or undo_partition_proc is running for this table` | the table lock is held | wait, or check for a dead session |
| `an unfinished <mode> run exists; finish it first` | the stored position belongs to a run of another mode (`pmax` or `source`) | run that mode to the end |
| `an unfinished <method> drain exists; run it again with option method <method>` | the stored position belongs to a drain with another method | repeat with the same method |
| `an unfinished run copies from <source>` | the stored position belongs to a copy from another source | repeat with the same source |
| `an unfinished run pages in <order> order; run it again with option order <order>` | the stored position was made with another order | repeat with the same order |
| `the stored position does not fit this table; clear partition_data_position and restart` | the primary key changed since | clear the position in `part_config` |
| `an unfinished drain stages into <table>; option stage_table differs` | the stored drain uses another staging table | repeat with the same `stage_table` |
| `the table has triggers, which would fire for every staged row; pass allow_triggers to accept that` | a staged drain on a table that has triggers | pass `allow_triggers`, or drop the triggers |
| `staging table not found: <table>; check rows, then clear partition_data_position` | the staging table of an unfinished drain no longer exists | check what the staging table held before you clear `partition_data_position` and restart |
| `staging table has rows: <table>; check them, then drop it` | the drain had finished, but the staging table it was about to drop holds rows | check the rows, keep what you need, drop the table, then call again |
| `staging table already exists: <table>; drop it or pass stage_table` | a new staged drain finds a table with the staging name | drop it if it is yours, or pass another `stage_table` |
| `pmax did not shrink after a slice; stopped` | a slice created partitions but the row count of `pmax` did not drop | check for rows the split cannot place; fix or delete them |
| `partman: <server message>` | staging `CREATE`, `REMOVE PARTITIONING` or `DROP TABLE` failed | read `part_log` |
| `no primary key: <schema>.<table>; batches are paged by it` | batches page by the key | add a primary key |
| `primary key column <column> has a type that cannot be paged (binary, float, enum...)` | a primary key column is of a type that cannot be used to page | this table cannot be moved in batches by this routine |
| `column <column> of <table> is missing in <table>; same columns needed` | the two tables do not have the same column names | add the missing column so both tables match |
| `batch copied <n> rows but deleted <n>; source changed, rolled back` | rows of the source changed while the batch ran, so the delete removed another count than the copy | stop writers on the source and run again |
| `the stored position does not fit the primary key; clear partition_data_position and restart` | the key columns stored in the position differ from the table's key | clear `partition_data_position` in `part_config` and run again |
| `option ignored_columns must be a JSON array of column names` | the value is not an array of strings (also raised by `undo_partition_proc`) | pass a JSON array such as `["notes"]` |
| `invalid ignored column name: <name>` | a name that is empty, has a comma or is longer than 64 characters | pass real column names |
| `option ignored_columns needs a source table` | the option is set on a pmax drain | drop the option, or give a source table |
| `ignored column <column> exists in neither <table> nor <table>` | the name is in neither of the two tables | check the name |
| `ignored column <column> is the control column` | the control column cannot be ignored | remove it from the list |
| `ignored column <column> is part of the primary key` | a key column cannot be ignored | remove it from the list |
| `option method stage is not supported with time_encoder and time_decoder` | a staged drain on a custom time layout (also raised by `partition_data_async`) | use method `reorganize` |

### partition_data_async and partition_data_async_cancel

`partition_data_async_run` and the event raise nothing: an error of a job is stored in `part_async_queue.message` and the
job becomes `failed`. `not managed: <table>` (see above), `options must be a JSON object` and `unknown option <key>` are
raised as for `partition_data_proc`; the option value messages of `partition_data_proc` (`option batch_size must be an
integer ...`, `option method must be ...`) are raised by `partition_data_async` when the job
is queued.

| routine | message | cause | what to do |
|---|---|---|---|
| `partition_data_async` | `async job <id> is already pending or running for this table` | the table has a job that is not over | wait for it, or cancel it with `partition_data_async_cancel` |
| `partition_data_async` | `undo_partition_proc has not finished on this table` | `undo_in_progress` is 1 for the table | run `undo_partition_proc` to the end first |
| `partition_data_async` | `could not take the lock of the async queue; try again` | another call held `GET_LOCK('partman.async_queue')` for 5 seconds | try again |
| `partition_data_async_cancel` | `no such async job: <id>` | no row with that id in `part_async_queue` | check the id |
| `partition_data_async_cancel` | `async job <id> is already <status>` | the job is `done`, `failed` or `cancelled` | nothing to cancel; queue a new job if needed |
| `partition_data_async_cancel` | `async job <id> has just finished` | the job ended between the check and the update | read its status in `part_async_queue` |

### undo_partition and undo_partition_proc

| message | cause | what to do |
|---|---|---|
| `partition_data_proc or undo_partition_proc has not finished on this table` (`undo_partition`) | an unfinished copy | finish it, or use `undo_partition_proc` |
| `partition_data_proc has not finished on this table` (`undo_partition_proc`) | an unfinished `partition_data_proc` owns the table | run it to the end |
| `table is not partitioned: <table>` | the table has no partitions, so there is nothing to undo | if only the `part_config` row is left, use `config_cleanup` |
| `batch failed, rolled back: errno <n>: <server message>` | as for `partition_data_proc`; also logged as `undo` `error`; the caller sees the text cut at 128 characters, the full text is in the `message` column of the `part_log` row | fix the cause and run `undo_partition_proc` again |
| `option delete_source cannot be false: undo moves the rows out of the table` | option `delete_source` is false | drop the option |
| `another partition_data_proc or undo_partition_proc is running for this table` | the table lock is held | wait, or check for a dead session |
| `target table required: the table has rows to move` | the table has rows and no target was given | pass a target table |
| `target table must be schema-qualified, e.g. app.events_plain` | the target name has no `schema.` | write `schema.table` |
| `target table not found: <table>` | the target table does not exist | create it with the same columns, or check the name |
| `the target table is the managed table itself` | the target is the table being undone | give another table |
| `the target table must not be partitioned` | the target has partitions | give a plain table |
| `rows arrived while moving; stop the writers and run again` | rows were in the table after the last batch, before or after `REMOVE PARTITIONING`, so writers were active. The rows and the `part_config` row are kept; the table may already be unpartitioned | stop the writers and run `undo_partition_proc` again (`keep_partitions` false) |
| `partman: <server message>` | `REMOVE PARTITIONING` failed | read `part_log` |

### run_analyze

| message | cause |
|---|---|
| `table does not exist: <schema>.<table>` | the configured table is gone; only raised when one table is asked for. A run over all tables logs the `error` row and goes on |
| `partman: <server message>` | `ANALYZE TABLE` failed after the retries; read the `error` row in `part_log` |
| `server is read only (setting skip_read_only is on); not analyzed` | one table was asked for on a read-only server. A call for all tables returns one `note` row and logs nothing |
| `Group Replication member is not PRIMARY (role <role>; setting skip_read_only is on); not analyzed` | the same on a member that is not the primary |

### show_* routines, dump and check routines

| routine | message | cause |
|---|---|---|
| `show_partitions` | `order must be 'ASC' or 'DESC'` | the order argument has another value |
| `show_partition_info` | `partition not found: <name>` | the table has no partition with that name |
| `show_partition_name` | `value is not a valid date or datetime` | time table: the value cannot be read as a date or datetime |
| `show_partition_name` | `value is not an integer` | id table: the value is not an integer |
| `show_partition_name` | `unexpected layout: no partition before pmax` | the table has no partition ahead of `pmax`, so the layout is broken |
| `show_partition_name` | `partition boundary is past the supported DATETIME range` | the boundary of the partition for that value is past year 9999 |
| `dump_partitioned_table_definition` | `table has no partitions: <table>` | the table is not partitioned |

### Custom time encoder and decoder

Raised by `create_parent` when it checks `time_encoder` and `time_decoder` on a sample of instants, and by the
routines that call them later.

| message | cause | what to do |
|---|---|---|
| `time_encoder and time_decoder go together` | only one of the two is given | give both |
| `time_encoder must be schema.function` | the name is not `schema.function` of plain identifier characters (same for `time_decoder`) | write `schema.function` |
| `time_encoder is not a function: <name>` | the name is not a stored `FUNCTION` (same for `time_decoder`) | create it, or check the name |
| `time_encoder must be DETERMINISTIC` | the function is not declared `DETERMINISTIC` (same for `time_decoder`) | recreate it with `DETERMINISTIC` |
| `time_encoder must be SQL SECURITY DEFINER`, `time_decoder must be SQL SECURITY DEFINER` | the function is `SQL SECURITY INVOKER`. Checked at create time and again before every call | recreate it with `SQL SECURITY DEFINER` |
| `time_encoder must take one parameter` | the function takes none or more than one (same for `time_decoder`) | give it exactly one parameter |
| `time_encoder text must be 1-38 of 0-9 A-Z a-z _ . : -` | the text bound is empty, longer than 38 or has another character | change the encoder |
| `time_encoder must return an integer` | an integer column, and the encoder returned something else | return a whole number |
| `time_encoder value does not fit the column` | the bound is longer than the column or outside its integer range | use a wider column |
| `round trip failed at <datetime>` | the decoder does not give back the instant the encoder was given | fix the pair |
| `time_encoder is not increasing at <datetime>` | the bounds do not grow with time (text also under a case-insensitive collation) | make the encoder strictly increasing |
| `time_encoder returned NULL` | the encoder gave NULL for an instant | return a value for every instant |
| `time_encoder returned more than 38 characters` | the bound text is too long | shorten it |
| `time_encoder text does not fit 40 characters once quoted` | quoting added escape characters | avoid quotes and backslashes |
| `time_decoder returned NULL` | the decoder gave NULL for a stored bound | return a datetime for every bound |
| `time_decoder returned an invalid datetime` | the decoder gave a zero or partial date | fix the decoder |
| `time encoder returned NULL for a partition bound` | during maintenance or creation of partitions, the encoder gave NULL | fix the encoder |
| `bound of partition <n> does not match time_encoder` | adopting a table: an existing bound is not what the encoder gives for that instant | change the encoder, or fix the layout |

### export_partition, export_pending and record_export

| message | cause | what to do |
|---|---|---|
| `not managed: <table>` | as in [Shared by routines that take a table name](#shared-by-routines-that-take-a-table-name) | register the table |
| `partition name is required` | `p_partition` is NULL or empty | pass the partition name |
| `export_target is not set for <table>` | `export_pending` for one table that has no `export_target` | set `part_config.export_target` |
| `no target: pass the option target or set part_config.export_target` | no `target` option and no `export_target` | pass one of them |
| `option target must be a string` | `target` is not a JSON string | pass a string |
| `option format must be a string` | `format` is not a JSON string | pass a string |
| `target is longer than 512 characters` | `target` or `export_target` is too long | shorten it |
| `target must be s3-<region>://bucket/prefix or file:///dir/prefix` | the server-side routines accept only these two forms | use one of them |
| `format must be csv or text` | `export_partition` or `export_pending` with another format | use `csv` or `text`; `parquet` goes through `record_export` |
| `format must be 1 to 8 lower case letters or digits` | `record_export` with another format | for example `parquet` |
| `manifest row exists for <partition> (<format>, <status>): pass overwrite` | `part_export` already has a row for the partition and format | pass `"overwrite": true` to replace it |
| `no archive table and no partition named <name>` | neither the archive table nor the partition exists | check the name with `show_partitions` |
| `cannot export a restored table: remove [partman:restored] from its comment first` | the archive table was created by `restore_partition` | remove the mark from the table comment when the table is complete |
| `cannot export a table with INVISIBLE columns, SELECT * leaves them out: make them VISIBLE` | the file would not hold the values of those columns | make the columns VISIBLE, then export |
| `option rows is required` | `record_export` without `rows` | pass the number of rows the client wrote |
| `option rows must be an integer >= 0` | `rows` is not a non-negative integer | pass an integer |
| `a maintenance run or another manual operation holds the lock partman.maintenance; try again later` | `export_partition` waited `lock_wait_timeout` seconds | try again later |

A failed export is not an error of the call: it is a `failed` row in `part_export` and an `error` row in `part_log`.

### restore_partition

| message | cause | what to do |
|---|---|---|
| `not managed: <table>` | as in [Shared by routines that take a table name](#shared-by-routines-that-take-a-table-name) | register the table |
| `partition name is required` | `p_partition` is NULL or empty | pass the partition name |
| `unknown option <key>` | a key other than `target`, `restore_schema`, `replace`, `allow_live`, `dry_run`, `verify` | remove it |
| `option <key> must be true, false, 1 or 0` | `replace`, `allow_live`, `dry_run` or `verify` has another value | pass `true`, `false`, `1` or `0` |
| `options verify and dry_run cannot be combined` | both are true | pass one |
| `option target must be a string` | `target` is not a JSON string | pass a string |
| `target is longer than 512 characters` | `target` is too long | shorten it |
| `target must be s3-<region>://bucket/prefix or file:///dir/prefix` | another form | use one of them |
| `option restore_schema must be a string` | `restore_schema` is not a JSON string | pass a string |
| `restore_schema is longer than 64 characters` | the name is too long | shorten it |
| `a maintenance run or another manual operation holds the lock partman.maintenance; try again later` | the lock was not free within `lock_wait_timeout` seconds | try again later |
| `managed table does not exist: <schema>.<table>` | the table in `part_config` is gone | check `part_config` |
| `no verified export of <partition> in part_export` | no manifest row with status `verified` and format `csv` or `text` | `export_partition` first, or check `part_export` |
| `parquet cannot be restored by the server, read it with DuckDB` | the latest verified export is Parquet | read it with DuckDB, see [tiered_storage.md](tiered_storage.md#restore) |
| `format <format> cannot be restored by the server, use an external tool` | the verified export has another format | use the tool that wrote it |
| `manifest of <partition> has no row count` | `rows_exported` is NULL | export again with `overwrite` |
| `partition <partition> still exists in <table>: pass allow_live` | the partition is still in the managed table | pass `"allow_live": true` if that is what you want |
| `schema <schema> does not exist` | `restore_schema` (or `retention_schema`) is not a schema | create it or pass another |
| `table <schema>.<table> already exists: pass replace` | the archive table exists | pass `"replace": true` |
| `table <name>_mpmold exists (restore pending?): run verify, or rename it` | an earlier replace left the old table; only a `verify` call is accepted while it exists | check which table holds the data, then run `verify`, or drop one table and rename the other by hand |
| `cannot replace a table with INVISIBLE columns, the export does not hold them` | `replace` over an archive table with INVISIBLE columns | make the columns VISIBLE and export again, or restore into another `restore_schema` |
| `cannot replace a table marked [partman:unexported]: no export holds its rows, rename it first` | the archive table was made after the verified export of its partition, see `docs/tiered_storage.md` | `RENAME TABLE` it, then restore |
| `table <name> does not wait for a restore: nothing to verify` | `verify` on a table without the mark `[partman:pending]`: already verified, or not created by `restore_partition`. Before this check, a count that differed dropped the table | nothing to do for a verified table. A restore left pending by version 1.2.0 has no mark: drop the empty or partial table and restore again |
| `table <schema>.<table> does not exist: nothing to verify` | `verify` without the table of a first call | call without `verify` first |
| `restore failed errno <n>: <server text>` | the load was refused (a missing file, the `FILE` privilege, `secure_file_priv`); the text is cut at 128 characters | fix the cause; the table of the call was dropped |
| `restore row count differs: table <n>, manifest <m>` | the loaded table has another count | check the files and the format; the table of the call was dropped |

The refusals before the load create nothing and log no `restore` row. The two last messages log an `error` row. The
`pending` answer of MySQL is not an error: it is a `skip` row and a result row.

### convert_verify

| message | cause | what to do |
|---|---|---|
| `table names must be schema.table` | a name without a schema | write `schema.table` |
| `source and new table are the same table` | both arguments name one table | pass the plain table and its partitioned copy |
| `not managed: <table>` | `p_new` is not in `part_config` | register it with `create_partition` |
| `table not found: <table>` | one of the two tables does not exist | check the names |
| `the two tables do not have the same columns` | the copy was created with other columns | recreate it with `CREATE TABLE ... LIKE` |
| `option checksum_columns must be a JSON array of 1 to 64 column names` | `checksum_columns` is not an array, or has no or too many names | pass an array |
| `option checksum_columns must be a JSON array of column names` | an element is not a string | pass names only |
| `checksum column not found: <name>` | the name is not a column of the source | check the spelling |
| `option where must be a string of at most 2000 characters` | `where` is not a string or too long | shorten it |
| `verification failed: <message>` | the counts or the checksums differ and `strict` is true | read the message (`row_count` or `checksum`), copy the missing rows, call again; `"strict": false` returns the result without raising |

### convert_cutover

| message | cause | what to do |
|---|---|---|
| `table names must be schema.table` | a name without a schema | write `schema.table` |
| `the table and its new table must be in the same schema` | the two names are in two schemas | create the copy in the schema of the table |
| `the table and its new table are the same table` | both arguments name one table | pass the plain table and `<t>_new` |
| `the old table name is too long (<n> > 64): give option old_name` | `<t>_old` is too long | pass `old_name` |
| `option old_name must be a string of 1 to 64 characters` | `old_name` has another type or length | fix it |
| `option old_name must differ from both table names` | `old_name` equals one of the two tables | choose another name |
| `already converted: <table> is partitioned and managed (rollback: option rollback)` | the conversion is done, or `part_log` no longer has the rows of the call (`log_retention_days`, default 90) | nothing to do, or call with `"rollback": true`. When the rows of the call are gone from `part_log`, check with `convert_verify` before you drop the old table |
| `names are swapped, but that call did not finish: rows may be missing. Keep the old table, see part_log` | an earlier call stopped after the `RENAME` (a crash or an error), so `part_log` has no `done` row for it | do not drop the old table (`<t>_old` or `old_name`). Follow [Server crash during an operation](troubleshooting.md#server-crash-during-an-operation), or the message of the `error` row in `part_log`. The message stays after a repair by hand: check that one with `convert_verify` |
| `both names are in part_config: remove the row that is not of the partitioned table with config_cleanup` | the plain table was managed before, and its row was left. For a rollback: a leftover row of `<t>_new` | `CALL partman.config_cleanup('<schema>.<table>')` for the leftover name, then call again |
| `not managed: <table>` | `p_new` is not in `part_config` (for a rollback: neither name is, `not managed: <t> and <t_new> are in part_config under neither name`) | register it, or check the names |
| `table not found: <table>` | a table does not exist | check the names |
| `<table> is not a partitioned table` | `p_new` has no partitions | create it with `create_partition` |
| `<table> is already partitioned` | the plain table is partitioned | nothing to convert |
| `<table> has a foreign key (or is referenced by one): partitioned tables cannot have them` | MySQL and MariaDB cannot partition such a table | drop the keys first |
| `the table and its new table do not have the same columns` | the copy has other columns | recreate it with `CREATE TABLE ... LIKE` |
| `the two tables differ in the generated column <column>` | a column is generated in one table and not in the other, or its expression differs | recreate the copy with `CREATE TABLE ... LIKE` |
| `cannot read the highest value of column <column> of <schema>.<table>` | the highest key value could not be read as a literal | check the primary key column |
| `id collision, ids <first> to <last> of <old> may be reused in <live>` | the live table handed out ids before the counter was raised. Raised after the `RENAME` | compare that id range in the old table and the live table before any other step |
| `no primary key: <table>` | the tail copy pages by primary key | add one |
| `table already exists: <schema>.<old>` | the name for the old table is taken | pass `old_name` or drop the leftover |
| `<table> is not a partitioned table: nothing to roll back` | rollback on a table that is not partitioned | nothing to do |
| `the old plain table <schema>.<old> was not found` | rollback without the old table | restore it from a backup, or keep the partitioned table |
| `the table and the old table do not have the same columns` | rollback with a changed old table | compare the two tables |
| `partition_data_proc or undo_partition_proc has not finished on this table` | an unfinished run owns the table | finish it |
| `a maintenance run or another manual call holds the lock partman.maintenance; try again later` | the lock did not come in `lock_wait_timeout` seconds | try again later |
| `partition_data_proc is running on this table; wait for it to finish` | another session holds `partman_data_<id>` | wait |
| `verification failed before the swap, nothing changed: <message>` | `pre_verify` found a difference below the watermark | finish the copy, check with `convert_verify`, call again |
| `nothing changed: <n> rows of the new table are not in the old one, see part_log` | with `pre_verify`: rows were deleted from the old table after they were copied, and the swap would bring them back. A row that something else wrote to the new table counts too | delete the rows from the new table (`part_log` has the first 10 keys), call again. For rows below the highest copied key the comparison comes first and says `verification failed before the swap`, without keys |
| `names are swapped, but <n> rows of the new table are not in the old one, see part_log` | the same, found after the swap (`pre_verify` off, or a delete just before the swap). `part_config` already names the live table. The final comparison was not made | delete the rows from the live table, then compare with `convert_verify`. Do it before a rollback with `copy_back`, which would copy them to the old table |
| `verification failed after the swap (names are swapped, rollback restores them): <message>` | the final check failed. `part_config` already names the live table. The `error` row in `part_log` says which rows were compared | read the row in `part_log`, then fix the difference or call with `"rollback": true` |
| `cutover aborted, no name changed: <message>` | the `RENAME` did not run, for example a metadata lock outlasted `lock_wait_timeout` | close the long transaction and call again |
| `rollback done but the tables differ: <message>` | the plain table and the partitioned table differ. Rollback copies inserted rows only: updates and deletes made on the partitioned table are not copied back. The names are swapped back and `part_config` names `<t>_new` | compare the tables before dropping anything |

A failure logs one `convert_cutover` `error` row with the state of the names. After a `RENAME`, the message
starts with `failed after the RENAME, the names are swapped (convert_cutover(t, t_new, {"rollback": true}) restores them): `.
After a rollback `RENAME` it starts with `rollback failed after the RENAME: <t> is the plain table again and
part_config names <t_new>. Updates and deletes made on the partitioned table are not copied back, and its new rows
may be missing from <t>: compare them before dropping <t_new>: `. Before a `RENAME` it starts with
`failed, no name changed: `. `convert_cutover` also raises the option errors of the other routines (`unknown option ...`, `option <name> must be ...`).

### Install and upgrade guards

`sql/guards.sql` runs first. It stops an install on an unsupported server with `partman: requires MySQL 8.0+ or
MariaDB 10.11+`. It stops a session whose `sql_mode` contains `ORACLE` or `NO_BACKSLASH_ESCAPES` with `partman:
install needs a sql_mode without ORACLE and NO_BACKSLASH_ESCAPES`. It also stops an install over an old layout, with `partman: part_config has an older layout; apply
updates/mysql_partman--<from>--<to>.sql first`. It checks `part_config` for six columns, in this order. The
first one missing names the script to apply: `maintenance_last_run` (`0.2.0--0.3.0`), `partition_method`
(`0.4.0--0.5.0`), `partition_data_in_progress` (`0.5.0--0.6.0`), `datetime_string` (`0.6.0--0.7.0`),
`time_decoder` (`0.8.0--0.9.0`), `export_warm_retention` (`1.0.0--1.1.0`). The steps 0.7.0 to 0.8.0, 0.9.0 to 1.0.0, 1.1.0 to 1.2.0 and 1.2.0 to 1.3.0 have no check: they change no table.
The step 0.8.0 to 0.9.0 adds `time_encoder` and `time_decoder`, and the routines name them, so the update must
come first. Apply the script, then install again. See [upgrading.md](upgrading.md).

A 0.8.0 to 0.9.0 update that stopped before its last step leaves `part_log` without the index `ix_config_run`.
The install then stops with `partman: part_log has an older layout (index ix_config_run missing); finish
updates/mysql_partman--0.8.0--0.9.0.sql`. Run the update again, then install.

### Internal

| message | where | cause |
|---|---|---|
| `boundary is outside the range of UNIX_TIMESTAMP` | `_time_to_bound` | a `range_unix_timestamp` boundary past the upper limit of `UNIX_TIMESTAMP`: year 3001 on MySQL 8.0.28 and later, 2038-01-19 on MariaDB before 11.5, 2106 on MariaDB 11.5 and later. A boundary at or before 1970-01-01 00:00:00 is not an error. Use a `DATETIME` column, or a shorter `premake` |
| `range_columns_custom bounds come from _encode_time_by` | `_time_to_bound` | internal misuse: the function was called for a `range_columns_custom` table. A caller should not see it |

## Queries

Last error per table:

```sql
SELECT l.table_schema, l.table_name, l.logged_at, l.action, l.message
  FROM partman.part_log AS l
  JOIN (SELECT table_schema, table_name, MAX(id) AS id
          FROM partman.part_log
         WHERE status = 'error' AND table_name IS NOT NULL
         GROUP BY table_schema, table_name) AS last_err ON last_err.id = l.id
 ORDER BY l.logged_at DESC;
```

Alerts in the last 24 hours, newest first:

```sql
SELECT logged_at, table_schema, table_name, action, message
  FROM partman.part_log
 WHERE status = 'alert' AND logged_at > NOW() - INTERVAL 24 HOUR
 ORDER BY logged_at DESC;
```

Runs and their duration. A run logs only when something happened, so the duration runs from its first row
to its last row, not from the start of the event:

```sql
SELECT run_id, MIN(logged_at) AS first_row, MAX(logged_at) AS last_row,
       TIMESTAMPDIFF(MICROSECOND, MIN(logged_at), MAX(logged_at)) / 1000000 AS seconds,
       COUNT(*) AS rows_logged,
       SUM(status = 'error') AS errors, SUM(status = 'alert') AS alerts
  FROM partman.part_log
 WHERE run_id IS NOT NULL
 GROUP BY run_id
 ORDER BY run_id DESC
 LIMIT 20;
```

Everything one run did to one table (replace the run id):

```sql
SELECT logged_at, action, status, statement, message
  FROM partman.part_log
 WHERE run_id = 42 AND table_schema = 'app' AND table_name = 'events'
 ORDER BY id;
```

Tables with no successful maintenance in the last 6 hours. `part_log` records changes, not visits: a table
that had nothing to do in that time also shows up, so read the result together with `maintenance_last_run`:

```sql
SELECT c.table_schema, c.table_name, c.maintenance_last_run
  FROM partman.part_config AS c
 WHERE NOT EXISTS (SELECT 1
                     FROM partman.part_log AS l
                    WHERE l.config_id = c.id
                      AND l.status = 'ok'
                      AND l.logged_at > NOW() - INTERVAL 6 HOUR)
 ORDER BY c.table_schema, c.table_name;
```

Rows by action and status, to see what the tool has been doing:

```sql
SELECT action, status, COUNT(*) AS n, MAX(logged_at) AS last_seen
  FROM partman.part_log
 GROUP BY action, status
 ORDER BY action, status;
```
