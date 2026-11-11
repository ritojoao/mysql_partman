# part_log and error reference

What mysql_partman writes to `partman.part_log` and every error it raises to the caller. The tables are
built from the routines under `sql/procedures/`. For views and alert rules see [monitoring.md](monitoring.md).
Describes version 0.9.0.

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
  One call of `run_maintenance` gets one `run_id`; rows of a dry run carry it too.
- `logged_at` has millisecond precision and is written in the time zone of the caller.
- A run over every table (not a dry run) ends by deleting the oldest `part_log` rows beyond
  `log_retention_days` (at most 10000 per run). A failed purge does not fail the run.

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
| `analyze` | yes | yes | yes | yes | | | | `_maintain_core` (option analyze of a run), `run_analyze` | `ANALYZE PARTITION` after a run, or `ANALYZE TABLE` from `run_analyze` (via `_exec`); `error` without a statement when the table to analyze does not exist |
| `gap_fill` | yes | yes | yes | yes | yes | | | `partition_gap_fill` | a `REORGANIZE PARTITION` that splits a wide partition into pieces (via `_exec`); `alert` when a gap is refused |
| `partition_data` | | yes | yes | yes | | | | `partition_data_proc` | progress of a pmax drain or a copy from a source table: slices, resume and end of run (`ok`); the staging statements (via `_exec`); `error` for a batch that failed and was rolled back |
| `undo` | | yes | yes | yes | | | | `undo_partition`, `undo_partition_proc` | `REMOVE PARTITIONING` or `DROP PARTITION` while undoing (via `_exec`); `ok` rows without a statement for progress, resume and end of run; `error` for a batch that failed and was rolled back |
| `config_cleanup` | | yes | | | | | | `config_cleanup` | the `part_config` row was removed; table and partitions are untouched. Written before the row goes |
| `maintenance` | | | | yes | | yes | yes | `_run_maintenance`, `_maintain_one`, `_maintain_core` | the run or the table as a whole, not one statement; see below |

Status values, all of them: `ok`, `dry_run`, `retry`, `error`, `alert`, `skip`, `skipped`. Seven statuses,
eleven actions.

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
| `skip` | `another maintenance run holds the lock` | `GET_LOCK('partman.maintenance')` was taken; no table, no `run_id` |

`skip` and `skipped` are two different statuses and both exist. `skip` is the contended run, `skipped` is a
table or a whole server that was left alone on purpose.

Other messages by action:

| action | status | message | meaning |
|---|---|---|---|
| any via `_exec` | `retry`, `error` | `attempt <n>, errno <e>: <server message>` | which attempt, and the error the server gave |
| `retention` | `error` | `retention_keep_table = 1 cannot work with subpartitions (EXCHANGE is refused); set it to 0` | archive mode on a subpartitioned table |
| `retention` | `error` | `archive table <table> already exists and holds rows; partition <name> not archived` | the archive table is not empty |
| `partition_data`, `undo` | `error` | the server message of the failed batch | the batch was rolled back; the same message is raised to the caller |
| `partition_data` | `ok` | `resumed after <n> rows`, `slice <n>: partitions created up to <value>` and similar | progress |
| `undo` | `ok` | `partitioning removed; part_config row kept`, `partitioning removed; removed from part_config`, `resumed`, `stopped after <n> batches (option batches); run again to resume` | progress and end |
| `config_cleanup` | `ok` | `removed from part_config; table and partitions untouched` | one row per call |

## Alerts and what to do

An `alert` means the run chose not to do something and the table needs a person. It never stops the run.
Alerts are counted by `partman.status.alerts_24h`. Only `error` and `alert` are counted in the 24 hour columns;
`skip` and `skipped` are not.

| action | message starts with | cause | what to do |
|---|---|---|---|
| `check_pmax` | `more than <n> row(s) in pmax (pmax_repair_max_rows); pmax is not reorganized and no partitions are added until it is drained` | `pmax` holds more rows than `pmax_repair_max_rows` | drain it with `partition_data_proc` ([cookbook.md](cookbook.md)), or raise the setting if the rows are legitimate |
| `check_pmax` | `<n> row(s) in pmax, max <column> = <value>; new partitions will be added to cover them` | a few rows landed in `pmax` | nothing to do for the run; the next split moves them. Look at why the data is ahead of the partitions (`premake` too small, bad dates) |
| `premake` | `more than max_partitions_per_run (<n>) partitions needed; nothing created. Check pmax for bad rows or raise the limit.` | a far-future row or a long stop would need too many partitions | check `pmax` for bad rows; raise `max_partitions_per_run` or run `create_partition_time` by hand |
| `premake` | `would exceed 8192 partitions (<current> + <needed>[, <n> subpartitions each]); nothing created` | the MySQL limit is near | lengthen the interval, enable retention, or archive. See `partitions_left` in `partman.status` |
| `retention` | `retention_keep_table = 1 needs EXCHANGE PARTITION, which MySQL refuses on a table with columns added or dropped with ALGORITHM=INSTANT (TOTAL_ROW_VERSIONS = <n>). Retention skipped; ...` | the table has instant columns | rebuild the table (`ALTER TABLE ... ENGINE=InnoDB`) or set `retention_keep_table = 0` |
| `gap_fill` | `partition <name> not split: ...` | the split would produce an invalid or clashing layout, for example a piece with the name of another partition, or rows in a partition that would be refused | read the message; it is also in the result set of `partition_gap_fill` |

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
| `not managed: <table>` | no `part_config` row for the table (or `configuration id <id>` for an internal call by id) | create it with `create_parent`, or check the schema-qualified name and its case |

Routines that raise this: `run_maintenance`, `run_maintenance_proc`, `check_unique`, `config_cleanup`,
`create_partition_time`, `create_partition_id`, `drop_partition_time`, `drop_partition_id`,
`dump_partitioned_table_definition`, `partition_data_proc`, `partition_gap_fill`, `run_analyze`,
`show_partition_info`, `show_partition_name`, `show_partitions`, `undo_partition`, `undo_partition_proc`.

### create_parent

| message | cause | what to do |
|---|---|---|
| `type must be 'time' or 'id'` | the type argument is neither | pass `time` or `id` |
| `premake must be >= 0` | negative premake | pass zero or more |
| `table must be schema-qualified, e.g. app.events` | no `schema.` in the name | write `schema.table` |
| `table not found: <table>` | the table does not exist | check the name |
| `already managed: <table>` | a `part_config` row exists | use another call or `config_cleanup` first |
| `column not found: <column>` | the control column is not in the table | check the name |
| `<column> is nullable; the control column must be NOT NULL` | partitioning needs NOT NULL | `ALTER TABLE ... MODIFY ... NOT NULL` |
| `time partitioning needs a DATE or DATETIME column (or TIMESTAMP, integer with epoch, BINARY(16) with uuid)` | wrong column type for `time` | change type or use option `epoch`, `uuid`, `text_format` |
| `id partitioning needs an integer column` | wrong column type for `id` | use an integer column |
| `column type <type> is not supported: use DATE, DATETIME or TIMESTAMP, integer, uuid, or CHAR/VARCHAR text_format` | unsupported type | see the message |
| `a DATE column cannot be partitioned by <unit>s; use a DATETIME column` | interval finer than a day on DATE | use a DATETIME column or a day interval |
| `text_format <format> cannot be partitioned by <unit>s; use datetime, compact or iso8601` | text format too coarse for the interval | choose another format |
| `interval <interval> must divide 86400 seconds (one day) evenly` | second interval that does not fit a day | use a divisor of 86400 |
| `interval <interval> must divide 1440 minutes (one day) evenly` | minute interval that does not fit a day | use a divisor of 1440 |
| `invalid <type> interval: <text>` | the interval text cannot be parsed | see [usage.md](usage.md) for the format |
| `table is not empty; option allow_copy accepts one blocking table copy` | the table has rows and would be rebuilt | pass option `allow_copy`, or use `partition_data_proc` |
| `partitioned tables cannot have foreign keys, and this table has or is referenced by one` | MySQL restriction | drop the foreign key |
| `tables partitioned by SYSTEM_TIME (system versioning) are not supported` | MariaDB system versioning | not supported |
| `partition boundary is past the supported DATETIME range` | the first or last boundary is past year 9999 | use a later start or a shorter premake |
| `more than 8191 partitions would be created; use a later start_partition or a longer interval` | limit (without subpartitions) | see message |
| `more than 8192 partitions and subpartitions would be created; use fewer, or a longer interval` | limit (with subpartitions) | see message |
| `uuid7 control columns are not supported on this server version` | server too old for the uuid function | upgrade or use another column |
| `partman: <server message>` | the partitioning `ALTER` failed; the `part_config` row is removed again | read the `error` row in `part_log` |
| `rows do not look like UUID_TO_BIN(UUID(), 1): the time-swapped v1 layout is required` | uuid v1 check on existing rows failed | the column must hold the swapped layout |
| `rows do not look like UUIDv7 text: the version digit 7 is expected at position 15` | uuid v7 check on existing rows failed | the column must hold v7 text |

Option checks of `create_parent` (and of the routines that read an options JSON):

| message | cause |
|---|---|
| `options must be a JSON object` | the options argument is not a JSON object |
| `unknown option <key>` | a key that does not exist |
| `option <key> must be <on, off, true, false, 1 or 0>` | boolean option with another value |
| `option <key> must be an integer from <min> to <max>[ or null]` | integer option out of range |
| `option dry_run must be true or false` | |
| `option premake must be an integer between <min> and 8000` | |
| `option epoch must be one of none, seconds, milliseconds, microseconds, nanoseconds` | |
| `option epoch needs an integer column, <column> is <type>` | |
| `option epoch: <unit> values up to the year 2100 (<type>) do not fit a <column type> column; use a wider column or a coarser epoch` | |
| `option text_format must be one of datetime, date, compact, iso8601, yyyymmdd` | |
| `option text_format needs a CHAR or VARCHAR column` | |
| `column is shorter than text_format <format>` | |
| `options text_format, epoch and uuid are exclusive` | two of the three given |
| `options uuid and epoch cannot be used together` | |
| `option uuid must be "v7" or "v1"` | |
| `uuid v1 is only supported as BINARY(16) from UUID_TO_BIN(UUID(), 1)` | |
| `option uuid needs a BINARY(16) column or a CHAR/VARCHAR of 36 characters or more, <column> is <type>` | |
| `option uuid needs a BINARY(16) column, <column> is <type>` | |
| `uuid v7 on a text column needs a case-insensitive collation` | |
| `option list needs an integer control column (id partitioning) and interval 1: one partition per id value` | |
| `option pmax cannot be true with option list: a LIST layout has no catch-all partition` | |
| `option start_partition must be a date or datetime string, e.g. '2026-11-01 00:00:00'` | |
| `option start_partition is not a valid date between 1970-01-01 and 2999-12-31` | |
| `option start_partition must be an integer for id partitioning` | |
| `option start_partition cannot be used on a table that is already partitioned` | |
| `option offset_id is only for id partitioning` | |
| `option offset_id must be an integer from 0 to <n> (less than the interval)` | |
| `option date_trunc_interval is only for time partitioning` | |
| `option date_trunc_interval must be one of day, week, month, quarter, year` | |
| `option date_trunc_interval <unit> is finer than the interval unit <unit>` | |
| `option retention must be an interval string, e.g. '90 day'` | |
| `option retention: <text>` | the retention interval failed the interval parser |
| `option retention must be a positive integer for id partitioning` | |
| `option retention_schema must be a schema name of 1 to 64 characters` | |
| `option retention_schema: schema not found: <schema>` | |
| `retention_keep_table needs EXCHANGE, which MySQL refuses on subpartitions; use false` | |
| `option maintenance_order must be a 32-bit integer or null` | |
| `option sub_partition_method must be "hash" or "key" (the only subpartitioning MySQL has)` | |
| `option sub_partition_expr must be a string: an expression for hash, column names for key` | |
| `option sub_partitions must be an integer from 1 to 1024` | |
| `option sub_partition_expr: only column names, numbers, operators and functions are accepted` | |
| `option sub_partition_expr: column not found: <column>` | |
| `option partition_data_directory must be an absolute directory path, or null` | |
| `option datetime_string needs time partitioning` | |
| `option datetime_string must be a string` | |
| `option datetime_string must have 2 to 32 characters` | |
| `option datetime_string may only use %Y %m %d %H %i %s and _` | |
| `option datetime_string must include %Y` | |
| `option datetime_string is coarser than the interval: names would repeat` | |

Adopting a table that is already partitioned (`create_parent` on a partitioned table):

| message | cause |
|---|---|
| `sub_partition options are for a new layout; an adopted table keeps the subpartitioning it has` | sub_partition options given |
| `subpartitioning <method> is not supported; HASH and KEY are` | other subpartitioning |
| `option list needs a table partitioned by LIST COLUMNS(<column>), found <method>` | |
| `a LIST COLUMNS(<column>) table: use option list (id column, one id per partition) to adopt it` | |
| `a LIST COLUMNS layout is adopted only when every partition holds exactly one integer value, VALUES IN (id)` | |
| `table must be partitioned by RANGE COLUMNS(<column>) or RANGE (TO_DAYS\|TO_SECONDS\|YEAR\|UNIX_TIMESTAMP(<column>)), found <method>` | |
| `a TO_DAYS, TO_SECONDS or YEAR layout needs a DATE or DATETIME column, without option epoch or uuid` | |
| `a UNIX_TIMESTAMP layout needs a TIMESTAMP column, <column> is <type>` | |
| `a TIMESTAMP column needs RANGE (UNIX_TIMESTAMP(<column>)), found <method>` | |
| `interval <interval> does not fit a TO_DAYS layout: its bounds are whole days; use a day or longer interval` | |
| `interval <interval> does not fit a YEAR layout: its bounds are whole years; use an interval of years, e.g. '1 year'` | |
| `last partition must be pmax (MAXVALUE), after another one; with no pmax partition use option pmax false` | |
| `option pmax false: the table has a MAXVALUE partition; drop it first or leave pmax at its default` | |
| `existing bounds do not look like UUID text (xxxxxxxx-xxxx-0000-0000-000000000000)` | |
| `existing bound <text> does not match text_format <format>` | |

### create_partition_time and create_partition_id

| message | cause | what to do |
|---|---|---|
| `table is partitioned by <type>, use create_partition_<type>` | the other routine is the right one | call the one named |
| `the value to create partitions up to is required` | NULL argument | pass a value |
| `unexpected layout: the last partition must be pmax VALUES LESS THAN (MAXVALUE), after another one` | layout does not match `has_pmax = 1` | repair the layout |
| `unexpected layout: a MAXVALUE partition, but the table is configured without pmax (has_pmax = 0)` | the opposite | repair the layout or the config |
| `partition boundary is past the supported DATETIME range; nothing created` | value too far | use an earlier value |
| `<n> partitions needed, more than max_partitions_per_run (<n>); nothing created` | request too large | raise the setting or ask for less |
| `would exceed 8192 partitions (<current> + <needed>[, <n> subpartitions each]); nothing created` | MySQL limit | ask for less |
| `pmax holds more than pmax_repair_max_rows (<n>) rows; drain it first` | rows in `pmax` | drain with `partition_data_proc` |
| `partman: <server message>` | the `REORGANIZE` failed after the retries | read the `error` row in `part_log` |

### run_maintenance, run_maintenance_proc and the maintenance event

Only `not managed: <table>` (see above) is raised to the caller. Errors of a table during the run do not
stop the run: they become a `maintenance` row with status `error` (see the table above). Two internal checks
can still stop one table with `partition boundary is past the supported DATETIME range`; the run records it as
`errno 1644: partman: partition boundary is past the supported DATETIME range` in a `maintenance` row.

### drop_partition_time and drop_partition_id

| message | cause | what to do |
|---|---|---|
| `table is partitioned by <type>, use drop_partition_<type>` | the other routine is the right one | call the one named |
| `no retention: pass p_retention or configure one` | no retention given or stored | pass it |
| `p_keep_table needs EXCHANGE, which MySQL refuses on subpartitions; pass 0` | archive mode with subpartitions | pass 0 |
| `schema does not exist: <schema>` | the archive schema is missing | create it |
| `a maintenance run or another manual drop holds the lock partman.maintenance; try again later` | another run is active | try again later |
| `retention failed: <message>` | a statement failed; `<message>` is the message of the first `error` row it wrote | read `part_log` |

### partition_gap_fill

| message | cause | what to do |
|---|---|---|
| `a maintenance run or another manual call holds the lock partman.maintenance; try again later` | another run is active | try again later |
| `partman: <server message>` | the `REORGANIZE` failed | read the `error` row in `part_log` |

### partition_data_proc

| message | cause | what to do |
|---|---|---|
| `batch failed, rolled back: <server message>` | a batch raised an error; it is also logged as `partition_data` `error` | fix the cause and run again; the position is kept |
| `option delete_source needs a source table` | option without a source | pass a source table |
| `option order must be 'ASC' or 'DESC'` | | |
| `option order DESC needs a source table: pmax is drained from the oldest value, partitions are created upwards` | | |
| `option method must be 'reorganize' or 'stage'` | | |
| `option method needs a pmax drain (no source table)` | | |
| `option stage_table must be a table name of 1 to 64 characters` | | |
| `option stage_table needs a pmax drain with option method stage` | | |
| `option allow_triggers needs a pmax drain with option method stage` | | |
| `undo_partition_proc has not finished on this table` | an unfinished undo owns the table | finish it |
| `source table must be schema-qualified, e.g. app.events` | | |
| `source table not found: <table>` | | |
| `the source table is the managed table itself` | | |
| `the table has no pmax partition (has_pmax = 0); there is nothing to drain` | | |
| `another partition_data_proc or undo_partition_proc is running for this table` | the table lock is held | wait, or check for a dead session |
| `an unfinished <mode> run exists; finish it first` | a stored position of another mode | run it to the end |
| `an unfinished <method> drain exists; run it again with option method <method>` | | repeat with the same method |
| `an unfinished run copies from <source>` | | repeat with the same source |
| `an unfinished run pages in <order> order; run it again with option order <order>` | | repeat with the same order |
| `the stored position does not fit this table; clear partition_data_position and restart` | the primary key changed since | clear the position in `part_config` |
| `an unfinished drain stages into <table>; option stage_table differs` | | repeat with the same `stage_table` |
| `the table has triggers, which would fire for every staged row; pass allow_triggers to accept that` | | pass the option or drop the triggers |
| `staging table not found: <table>; the drain cannot resume` | | |
| `staging table already exists: <table>; drop it or pass stage_table` | | |
| `pmax did not shrink after a slice; stopped` | a slice moved no rows | check for rows the split cannot place |
| `partman: <server message>` | staging `CREATE`, `REMOVE PARTITIONING` or `DROP TABLE` failed | read `part_log` |
| `no primary key: <schema>.<table>; batches are paged by it` | batches page by the key | add a primary key |
| `primary key column <column> has a type that cannot be paged (binary, float, enum...)` | | |
| `column <column> of <table> is missing in <table>; same columns needed` | source and target differ | align the columns |
| `batch copied <n> rows but deleted <n>; source changed, rolled back` | rows changed during the batch | stop writers on the source |
| `the stored position does not fit the primary key; clear partition_data_position and restart` | | clear the position |

### undo_partition and undo_partition_proc

| message | cause | what to do |
|---|---|---|
| `partition_data_proc or undo_partition_proc has not finished on this table` (`undo_partition`) | an unfinished copy | finish it, or use `undo_partition_proc` |
| `partition_data_proc has not finished on this table` (`undo_partition_proc`) | | finish it |
| `table is not partitioned: <table>` | nothing to undo | |
| `batch failed, rolled back: <server message>` | as for `partition_data_proc` | |
| `option delete_source cannot be false: undo moves the rows out of the table` | | |
| `another partition_data_proc or undo_partition_proc is running for this table` | | |
| `target table required: the table has rows to move` | | pass a target |
| `target table must be schema-qualified, e.g. app.events_plain` | | |
| `target table not found: <table>` | | |
| `the target table is the managed table itself` | | |
| `the target table must not be partitioned` | | |
| `rows arrived while moving; stop the writers and run again` | writers were active | stop writers |
| `partman: <server message>` | `DROP PARTITION` or `REMOVE PARTITIONING` failed | read `part_log` |

### run_analyze

| message | cause |
|---|---|
| `table does not exist: <schema>.<table>` | the configured table is gone; only raised when one table is asked for |
| `partman: <server message>` | `ANALYZE TABLE` failed |

### show_* routines, dump and check routines

| routine | message | cause |
|---|---|---|
| `show_partitions` | `order must be 'ASC' or 'DESC'` | |
| `show_partition_info` | `partition not found: <name>` | |
| `show_partition_name` | `value is not a valid date or datetime` | |
| `show_partition_name` | `value is not an integer` | |
| `show_partition_name` | `unexpected layout: no partition before pmax` | |
| `show_partition_name` | `partition boundary is past the supported DATETIME range` | |
| `dump_partitioned_table_definition` | `table has no partitions: <table>` | |

### Install and upgrade guards

`sql/guards.sql` stops an install over an old layout, with `partman: part_config has an older layout; apply
updates/mysql_partman--<from>--<to>.sql first`. See [upgrading.md](upgrading.md).

### Internal

| message | where | cause |
|---|---|---|
| `boundary is outside the range of UNIX_TIMESTAMP` | `_time_to_bound` | a TIMESTAMP table with a boundary past 2038-01-19 |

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
