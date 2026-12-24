# mysql_partman reference

This is the reference for every object in the `partman` schema. It describes the
target API for 1.0; each object carries the version that introduces it. Anything
marked later than the installed `partman.version()` is not there yet. See
[scope.md](scope.md) for the roadmap and [mysql_partman_howto.md](mysql_partman_howto.md)
for worked examples.

- [About](#about)
- [Conventions](#conventions)
- [Scheduling](#scheduling)
- [Creation](#creation)
- [Maintenance](#maintenance)
- [Inspection](#inspection)
- [Data movement](#data-movement)
- [Destruction](#destruction)
- [Tables](#tables)
- [Views](#views)
- [Scripts](#scripts)

## About

mysql_partman creates and maintains RANGE (and LIST) partitions on MySQL tables,
by time or by integer id. A table is registered once; after that a scheduled
procedure keeps partitions created ahead of the data and applies retention.

Key properties:

- Partitions are premade, so inserts never wait for DDL. Premake works by
  splitting an empty catch-all partition, `pmax`, which is a metadata-only change.
- If maintenance falls behind, rows land in `pmax` instead of failing. That is
  reported, and repaired automatically while it is small.
- Retention drops old partitions or exchanges them into standalone archive tables.
- Everything is logged in `partman.part_log`. Every maintenance entry point has a
  dry run.
- No table copy is ever started by scheduled maintenance.

## Conventions

- **Table names** are always passed as `'schema.table'`. Backticks are accepted
  and required when a name contains a dot; see [Table names](#table-names).
- **NULL means default** for every parameter.
- **Intervals** are strings: `'<n> <unit>'` with unit `second`, `minute`, `hour`,
  `day`, `week`, `month`, `year` (plural accepted), or the aliases `hourly`,
  `daily`, `weekly`, `monthly`, `quarterly`, `yearly`. Second, minute and hour
  intervals need a `DATETIME` or `TIMESTAMP` column and must divide one day
  (`'30 second'`, `'10 minute'`, `'6 hour'`; not `'7 second'`). Their partitions
  are named `pYYYYMMDD_HHMISS` after the lower bound, for example
  `p20261110_130045`. A short interval makes many partitions: a 1 second interval
  is 86400 a day, so maintenance stops at `max_partitions_per_run` (an alert in
  the log, nothing created) and a table never passes 8192 partitions; use a short
  `retention` and run maintenance more often than the interval times `premake`.
  For id partitioning the interval is an integer in a string, for example
  `'1000000'`.
- **Options** are passed as a JSON object: `'{"premake": 8, "retention": "90 day"}'`.
  Unknown keys raise an error.
- **Booleans** are `TINYINT(1)`: 1 or 0.
- **Results** come back as result sets, since a MySQL procedure cannot return a
  value. There are no OUT-parameter variants; read the result set, or the session
  table `partman.partman_result` (next point).
- **Session result table.** The inspection and manual-operation procedures
  (`show_*`, `check_default`, `check_unique`, `partition_gap_fill`,
  `dump_partitioned_table_definition`, `drop_partition_*` on a dry run, ...) also leave
  their rows in the session temporary table `partman.partman_result`. Set
  `SET @partman_quiet = 1` to keep the result set from being sent and read the table
  instead, for example from another procedure or a test.
- **Errors** in arguments raise `SQLSTATE '45000'` with a message starting with
  `partman: `.
- Objects whose name starts with `_` are internal.

## Scheduling

Maintenance must be called regularly. Two ways:

- The event `partman.run_maintenance_event` calls `run_maintenance()` every hour.
  It needs `event_scheduler = ON` (the default from MySQL 8.0; off by default on
  RDS/Aurora, where it is set in the parameter group).
- Any external scheduler: `mysql -e "CALL partman.run_maintenance()"`.
- One event per application schema, each with its own schedule and DEFINER: see
  [maintenance_event_definition](#maintenance_event_definition).

A second event, `partman.partition_data_async_event`, works off the queue of
[partition_data_async](#partition_data_async) every minute. It is created disabled.

Choose an interval of at most half the smallest partition interval. For hourly
partitions run it every 10 or 15 minutes:

```sql
ALTER EVENT partman.run_maintenance_event ON SCHEDULE EVERY 15 MINUTE;
```

Running more often is harmless; a run with nothing to do executes no DDL.

## Creation

### create_parent

*Since 0.1.0.*

```sql
CALL partman.create_parent(p_table, p_column, p_type, p_interval, p_premake);
```

The short form. Registers a table and creates its first partitions.

| argument | meaning |
|---|---|
| `p_table` | `'schema.table'` |
| `p_column` | partitioning column |
| `p_type` | `'time'` or `'id'` |
| `p_interval` | see Conventions |
| `p_premake` | partitions to keep ahead of the current one; NULL = setting `default_premake` (4) |

The table must be empty and unpartitioned, or already partitioned in a layout
mysql_partman understands (it is then adopted unchanged). Validation done before
any DDL:

- the control column exists, is `NOT NULL`, and has a supported type; (a nullable column is refused: NULL rows would sit in the lowest partition and retention would remove them);
- every PRIMARY and UNIQUE key includes the control column;
- the table has no foreign keys in either direction;
- the table is InnoDB and has no FULLTEXT or SPATIAL index;
- the table is not already managed.

An argument error is raised before any of that: `partman: type must be 'time' or 'id'`, or
`partman: premake must be >= 0`. The call then runs `create_partition` with the type given, so every other
error of that procedure applies.

### Table names

Every `table` argument (`p_table`, and the source and target tables of `partition_data_proc` and
`undo_partition_proc`) is read by one parser, `_split_name`. The parameter holds up to 261 characters: two
quoted parts of 64 characters with every backtick doubled.

- Accepted forms: `app.events`, `` `app`.`events` ``, and mixed (`` `app`.events ``, `` app.`events` ``).
- Inside backticks every character is literal, including dots, spaces, quotes and backslashes. A backtick is
  written twice: `` `t``x` `` is the table ``t`x``.
- Without backticks a part has no dot and no backtick; the schema ends at the first dot. A dot in a name needs
  backticks: `` `a.b`.`c` ``.
- One dot between the two parts. Each part has 1 to 64 characters. Spaces are kept as typed, nothing is trimmed.
- Refused: NULL or empty text, one part only, an empty part (`a.`, `.b`), three parts (`a.b.c`,
  `` `a`.`b`.`c` ``), text after a closing backtick, an unterminated quote, a part over 64 characters. The
  procedures that create or move data fail with `table must be schema-qualified, e.g. app.events` (the source and
  target tables of `partition_data_proc` and `undo_partition_proc` have their own text with `source` or
  `target`); the read-only procedures fail with `not managed: <name>`.
- *Since 1.3.0.* A table of the schema `mysql`, `sys`, `partman`, `information_schema` or `performance_schema` (any
  letter case) is refused with `partman: schema <name> is reserved: partman does not work on its tables`. The refusal
  holds for a `part_config` row that already exists, in every procedure that reads it, `config_cleanup` included.
  Remove such a row with `DELETE FROM partman.part_config`.

### create_partition

*Since 0.3.0.*

```sql
CALL partman.create_partition(p_table, p_control, p_interval, p_options);
```

The full form. The partition type (`time` or `id`) is derived from the column
type: `DATE`, `DATETIME` and `TIMESTAMP` are `time`, integers are `id`, and an integer column with
the option `epoch` is `time`. A `TIMESTAMP` column is partitioned by `RANGE (UNIX_TIMESTAMP(col))`
and the session time zone of the call is stored (see [TIMESTAMP columns and time zones](#timestamp-columns-and-time-zones)).
Options:

| key | default | meaning |
|---|---|---|
| `premake` | setting `default_premake` (4) | partitions kept ahead; integer 1 to 8000 (`create_parent` also accepts 0); a `default_premake` of 0 is described in the Settings table |
| `start_partition` | current period / 0 | first partition: a `'YYYY-MM-DD'` or `'YYYY-MM-DD hh:mm:ss'` string (1970-01-01 to 2999-12-31) or an integer; aligned down to the grid and created through the current period + premake. Rejected for a table that is already partitioned |
| `offset_id` | 0 | `id` only, 0 to interval - 1: boundaries on `offset + n * interval`, e.g. interval 1000 and offset 1 give 1, 1001, 2001 |
| `date_trunc_interval` | none | `time` only: `'day'`, `'week'`, `'month'`, `'quarter'` or `'year'` (any case), not finer than the interval. Truncates the first boundary at creation, e.g. `'2 week'` with `'month'` starts on the 1st; later partitions continue from the last bound |
| `epoch` | `none` | integer column holds a Unix time in `seconds`, `milliseconds`, `microseconds` or `nanoseconds`; partitioning is then by time (*since 0.5.0*): `RANGE COLUMNS(col)` with integer bounds, the epoch value of the boundary in UTC whatever the session time zone. Every value up to the year 2100 must fit the column type (seconds: `INT UNSIGNED` or wider; the other units: `BIGINT`), otherwise the call is refused; a non-integer column is refused. `'none'` and `null` mean no epoch |
| `infinite_time_partitions` | 1 | 1: premake from the clock. 0: premake from the newest row, as pg_partman does by default |
| `automatic_maintenance` | 1 | `'on'`/`'off'`, true/false or 1/0. Off: only `run_maintenance_table` touches it |
| `retention`, `retention_keep_table`, `retention_keep_index`, `retention_schema` | none, 1, 1, NULL | see [Retention](#retention); `retention_schema` must already exist |
| `maintenance_order` | NULL | integer or `null`; lower runs first, NULL last, ties by schema and table name |
| `pmax` | true | false (*since 0.5.0*): no catch-all partition; the layout is grown with `ADD PARTITION` and an insert beyond the last partition fails; see [Layouts without pmax](#layouts-without-pmax). `part_config.has_pmax` records it |
| `list` | false | `true` (*since 0.5.0*), id columns with interval `'1'` only: `LIST COLUMNS(col)`, one partition per id value, no catch-all; see [LIST layouts](#list-layouts). Cannot be combined with `"pmax": true` |
| `uuid` | none | `"v7"` (*since 0.5.0, experimental*): a `BINARY(16)` column holds UUIDv7 values; see [UUIDv7](#uuidv7-experimental). `"v1"` (*since 0.7.0*) takes a `BINARY(16)` from `UUID_TO_BIN(UUID(), 1)`, and `"v7"` also takes a `CHAR`/`VARCHAR` of 36 or more characters; see [UUID v1 (swapped) and v7 as text](#uuid-v1-swapped-and-v7-as-text). Not with `epoch` or `list` |
| `text_format` | none | `"datetime"`, `"date"`, `"compact"`, `"iso8601"` or `"yyyymmdd"` (*since 0.7.0*): a `CHAR`/`VARCHAR` column holds a time as fixed-width text; see [Text time columns](#text-time-columns). Not with `epoch` or `uuid` |
| `time_encoder`, `time_decoder` | none | (*since 0.9.0*) two user functions, `"schema.function"`, that turn an instant into the value of an integer or `CHAR`/`VARCHAR` control column and back; see [Custom encoder](#custom-encoder). Both or neither; not with `text_format`, `epoch` or `uuid` |
| `allow_copy` | false | true: allow partitioning a non-empty table with one blocking table copy (0.6.0) |
| `dry_run` | false | `true` (*since 0.7.0*, a JSON boolean): validate everything, change nothing, and return the `ALTER` plus online schema change command lines; see [dry_run](#dry_run-and-online-schema-change-command-lines). A non-empty table is not refused for `allow_copy` |
| `sub_partition_method`, `sub_partition_expr`, `sub_partitions` | none | subpartitions (*since 0.7.0*); see [Subpartitions](#subpartitions) |
| `partition_data_directory` | none | `DATA DIRECTORY` of new partitions (*since 0.7.0*); see [Data directory](#data-directory) |
| `datetime_string` | none | pattern for the date part of time partition names (*since 0.7.0*); see below |
| `time_zone` | none | `DATE` and `DATETIME` tables only (*since 1.2.0*): the time zone maintenance and "now" use for this table, whoever calls; see [DATE and DATETIME time zone](#date-and-datetime-time-zone). Refused for `TIMESTAMP` tables (they store the session zone of the call) |

`datetime_string` sets the date part of the names of time partitions, as pg_partman's column of the same name does.
The name is `p` plus `DATE_FORMAT(lower bound, datetime_string)`.

- Allowed tokens: `%Y`, `%m`, `%d`, `%H`, `%i`, `%s` and the literal `_` (2 to 32 characters, case-sensitive). `%Y` is required.
- It must be at least as fine as the interval, so no two partitions share a name: YEAR needs `%Y`; QUARTER and MONTH need
  `%m`; WEEK and DAY need `%m` and `%d`; HOUR adds `%H`; MINUTE adds `%i`; SECOND adds `%s`. `%Y%m` with a week interval is refused.
- Example: `'%Y_%m_%d'` on a day interval gives `p2026_11_10`.
- Only for time partitioning. Without it the names are `p20261110` (day, week, quarter), `p202611` (month), `p2026` (year),
  `p20261110_130000` (hour, minute, second).
- It applies only to partitions created from now on, by the manager or by maintenance. Existing partitions keep their names,
  and adopting an already partitioned table renames nothing. The value is stored in `part_config.datetime_string`.

### Supported control columns

| column type | partition type | method | since |
|---|---|---|---|
| `DATE`, `DATETIME[(n)]` | time | `RANGE COLUMNS(col)` | 0.1.0 |
| `TINYINT` … `BIGINT` | id | `RANGE COLUMNS(col)` | 0.1.0 |
| `TIMESTAMP[(n)]` | time | `RANGE (UNIX_TIMESTAMP(col))`, `RANGE (FLOOR(UNIX_TIMESTAMP(col)))` when n > 0 | 0.5.0 |
| integer + `epoch` | time | `RANGE COLUMNS(col)` with integer bounds | 0.5.0 |
| integer, interval `'1'`, option `"list": true` | id | `LIST COLUMNS(col)` | 0.5.0 |
| `BINARY(16)`, option `"uuid": "v7"` | time | `RANGE COLUMNS(col)` with `BINARY` bounds | 0.5.0, experimental |
| `CHAR(n)`/`VARCHAR(n)`, option `text_format` | time | `RANGE COLUMNS(col)` with string bounds | 0.7.0 |
| integer or `CHAR(n)`/`VARCHAR(n)`, options `time_encoder` and `time_decoder` | time | `RANGE COLUMNS(col)` with the bounds the encoder gives | 0.9.0 |

New tables get the method in the table, except that a `DATE` or `DATETIME` column is always
`RANGE COLUMNS` and `TIMESTAMP` is always `RANGE (UNIX_TIMESTAMP(col))`.

### dry_run and online schema change command lines

*Since 0.7.0.* `create_partition` with `"dry_run": true` runs every check of a normal call, except that a table
with rows is not refused for lacking `allow_copy`, and then changes nothing: no `ALTER`, no `part_config` row,
no session setting left behind. It returns one result set with the columns

| column | content |
|---|---|
| `alter_sql` | the full `ALTER TABLE ... PARTITION BY ...` statement the call would run; NULL when the table would be adopted |
| `partition_clause` | the same statement without `ALTER TABLE <table> `, the part an online schema change tool takes as its alter |
| `gh_ost` | ``gh-ost --database='<schema>' --table='<table>' --alter='<partition_clause>' --execute`` |
| `pt_osc` | ``pt-online-schema-change --alter '<partition_clause>' 'D=<schema>,t=<table>' --execute``; NULL when the schema or table name has a comma |
| `spirit` | ``spirit --host='<host:port>' --username='<user>' --password='<password>' --database='<schema>' --table='<table>' --alter='<partition_clause>'``; NULL on MariaDB, because spirit needs MySQL 8.0+. The host, user and password are placeholders to replace |
| `note` | `table would be adopted; no ALTER needed` when the table is already partitioned as expected; a message that `pt_osc` is NULL when a name has a comma; else NULL |

One `part_log` row is written with action `create_parent`, status `dry_run` and the statement. In the
lines the names and the clause are single-quoted for a POSIX shell (a single quote inside becomes ``'\''``); a name with
a comma gives no `pt_osc` line (it cannot be written in the DSN) and a `note`. Review and edit the lines (add
host, user, password options and the tool's own safety flags) before running them. The lines are not run by CI:
check them against your tool version (see the gh-ost, pt-online-schema-change and spirit docs for flags). Nothing in
mysql_partman runs gh-ost, pt-online-schema-change or spirit.

```sql
CALL partman.create_partition('app.events', 'created_at', '1 day', '{"premake": 4, "dry_run": true}');
```

**The gh-ost, pt-online-schema-change and spirit lines are not exercised by CI. gh-ost has limits with partitioned tables and with foreign keys; check the tool docs and test on a copy first.**

After the tool has finished, the same call without `dry_run` adopts the table. See
[Online with gh-ost or pt-online-schema-change](migrate_to_partman.md#online-with-gh-ost-or-pt-online-schema-change).

### Adopting an already partitioned table

*Since 0.5.0.* `create_partition` registers a table that is already partitioned when its layout is one
that maintenance can continue. The partitions are kept; premake is added right away. The method is
detected from the table and stored in `part_config.partition_method`:

| existing layout | `partition_method` | column | interval |
|---|---|---|---|
| `RANGE COLUMNS(col)` | `range_columns` | `DATE`, `DATETIME`, integer | any |
| `RANGE COLUMNS(col)` with integer bounds and option `epoch` | `range_int_epoch` | integer | any |
| `RANGE (UNIX_TIMESTAMP(col))`, `RANGE (FLOOR(UNIX_TIMESTAMP(col)))` | `range_unix_timestamp` | `TIMESTAMP` | any |
| `RANGE (TO_DAYS(col))` | `range_to_days` | `DATE`, `DATETIME` | whole days, weeks, months, quarters or years |
| `RANGE (TO_SECONDS(col))` | `range_to_seconds` | `DATE`, `DATETIME` | any (also hours and minutes) |
| `RANGE (YEAR(col))` | `range_year` | `DATE`, `DATETIME` | whole years (`'1 year'`, `'2 year'`) |
| `RANGE COLUMNS(col)` with `BINARY` bounds and option `uuid` | `range_columns_uuid7` | `BINARY(16)` | any |
| `RANGE COLUMNS(col)` with `BINARY` bounds and option `uuid` `"v1"` | `range_columns_uuid1` | `BINARY(16)` | any |
| `RANGE COLUMNS(col)` with string bounds and option `uuid` `"v7"` | `range_columns_uuid7_text` | `CHAR`, `VARCHAR` | any |
| `RANGE COLUMNS(col)` with string bounds and option `text_format` | `range_columns_text` | `CHAR`, `VARCHAR` | any the format allows; every bound must be a string of that format |
| `LIST COLUMNS(col)`, one value per partition, and option `list` | `list_columns` | integer | `'1'` |

Rules:

- The last partition must be `pmax VALUES LESS THAN (MAXVALUE)` after at least one other partition. A layout
  that ends in an ordinary bound is adopted only with `"pmax": false`; the option is refused on a table that
  has a `MAXVALUE` partition (`partman: option pmax false: the table has a MAXVALUE partition ...`).
- The partitions must be a single kind: a table partitioned by another expression (`DIV`, `MONTH`, ...), by
  `HASH` or `KEY`, or a `LIST COLUMNS` table adopted without option `list` is refused and nothing is
  registered. `epoch`, `uuid` and `text_format` are never detected from the table: pass them. A `CHAR`/`VARCHAR`
  column is adopted only with `text_format`, and every existing bound but `MAXVALUE` must be a string of exactly
  that format, else `partman: existing bound '...' does not match text_format <name>`.
- `TO_DAYS` and `TO_SECONDS` bounds are integers (`TO_DAYS('2026-11-11')` is 740296); `YEAR` bounds are the
  year after the partition's. All three work on a `DATE` or `DATETIME` column and show date-time bounds in
  `show_partitions` and the `partitions` view. An interval finer than the layout (`'1 hour'` on `TO_DAYS`)
  is refused with `partman: interval ... does not fit a TO_DAYS layout`.
- `start_partition` is refused for a table that is already partitioned.
- Rows that already sit in `pmax` beyond the layout are repaired right after registration, with a
  `check_pmax` alert in `part_log`, as for any maintenance run.
- A layout that does not match the configuration later (for example a `MAXVALUE` partition added to a
  `has_pmax = 0` table) is logged as an error by maintenance and `create_partition_time` raises
  `partman: unexpected layout`; the table is not touched.

### Layouts without pmax

*Since 0.5.0.* `{"pmax": false}` creates, or adopts, a layout that ends in the last real partition.
`part_config.has_pmax` is 0. Maintenance and `create_partition_time`/`create_partition_id` grow it with
`ALTER TABLE ... ADD PARTITION (PARTITION p... VALUES LESS THAN (...), ...)` instead of splitting `pmax`:
nothing is copied and no `check_pmax` exists for the table. It applies to time (all methods), id,
`TIMESTAMP`, epoch and UUIDv7 tables.

- An insert beyond the last bound fails in MySQL (`Table has no partition for value ...`). Keep `premake`
  large enough for the longest gap between runs.
- Premake counts from the clock (`infinite_time_partitions` 1) or from the newest row (0), as with `pmax`.
- Retention never removes the last partition (the one before `pmax` with `pmax`).
  `drop_partition_time` and `drop_partition_id` follow the same rule.
- `partition_gap_fill` splits the last partition too (there is no `pmax` to protect), `show_partitions` and
  the `partitions` view have no `is_pmax` row and `status.newest_partition` is the last partition.
- `check_default` looks only at tables with `has_pmax = 1`.
- `dump_partitioned_table_definition` writes the partition clause without `pmax` and the option
  `"pmax": false` in the generated `create_partition` call.

### LIST layouts

*Since 0.5.0.* `{"list": true}` on an id column with interval `'1'` gives `PARTITION BY LIST COLUMNS(id)`
with one partition per id, `VALUES IN (n)`, named `p<n>`. `partition_method` is `list_columns` and `has_pmax`
is 0 (a LIST layout has no catch-all partition). It suits small ranges of ids, such as a shard or a tenant
number, where every id gets its own partition.

- Premake counts from the highest id: the partition that holds it and `premake` ahead. Maintenance and
  `create_partition_id` append with `ADD PARTITION ... VALUES IN (...)`.
- An id with no partition is refused by MySQL on insert.
- In `show_partitions` and the `partitions` view a partition `p5` has `lower_bound` 5 and `upper_bound` 6
  (the value and value + 1).
- Retention by id compares the value + 1 of each partition with `MAX(col) - retention`, so `p4` holds ids
  below 5 and is dropped (or exchanged) only when `MAX(col) - retention >= 5`. The last partition stays.
- Refused: interval other than `'1'`, a time column, `"pmax": true`, a table with a partition that holds more
  than one value, a LIST table adopted without the option, and the option on a table that is not `LIST COLUMNS`.
- `partition_gap_fill` has nothing to fill and does nothing.

### UUIDv7 (experimental)

*Since 0.5.0, experimental.* `{"uuid": "v7"}` on a `BINARY(16)` column that holds UUIDv7 values (48 bits of
Unix time in milliseconds first, so the values sort by time). `partition_type` is `time`, `partition_method`
is `range_columns_uuid7`, the column is `RANGE COLUMNS(col)`, and the bound of a partition is the smallest
UUID of its boundary instant in UTC (the 48-bit millisecond count followed by 80 zero bits, `X'01A1...'`).
Naming, premake, retention, `pmax` repair, gap fill, `show_partitions` (bounds shown as UTC date-times) and
the manual procedures work as for `DATETIME`; `p_until` is a UTC date-time. `pmax` false works too.

- How MySQL renders a `BINARY` bound in `information_schema.PARTITIONS` differs by server version
  (`_binary 0x...` on 8.0.39). After creating or adopting, `create_partition` reads the bounds back and, when
  they do not come back as the instants that were written, removes the partitioning it just created and
  raises `partman: uuid7 control columns are not supported on this server version`. Nothing is registered.
  It works on 8.0.39, 8.4, the current latest image and MariaDB in the test suite (MariaDB shows a bound whose bytes
  are valid utf8 as a quoted string; `_bin_bound_hex` reads both forms).
- UUID versions other than 7 and 1, and a `BINARY(16)` column without the option, are refused.
- Experimental means the layout may change in a later 0.x release; keep it for tables you can rebuild.

#### UUID v1 (swapped) and v7 as text

Two more layouts, both `RANGE COLUMNS(col)` by time in UTC, with the same naming, premake, retention and repair
as the `BINARY(16)` v7 above:

| Option | Column | `partition_method` | Bound |
|---|---|---|---|
| `"uuid": "v7"` | `BINARY(16)` | `range_columns_uuid7` | `X'...'`, the milliseconds then zeros |
| `"uuid": "v7"` | `CHAR`/`VARCHAR`, 36 characters or more | `range_columns_uuid7_text` | `'xxxxxxxx-xxxx-0000-0000-000000000000'`, the lowercase hex of the milliseconds first |
| `"uuid": "v1"` | `BINARY(16)` | `range_columns_uuid1` | `X'1...'`, `1` then the 15 hex digits of the count of 100 ns intervals since 1582-10-15, then zeros |

- **v1 needs the swap**: the values must come from `UUID_TO_BIN(UUID(), 1)`. MySQL's `UUID()` is a v1 UUID, and the
  swap flag moves the time to the front so the values sort by time. Without the flag the time is scattered and no
  RANGE layout fits. When the table already holds rows, the first hex digit of `HEX(MIN(col))` and `HEX(MAX(col))`
  must be `1`, otherwise `create_partition` fails with `rows do not look like UUID_TO_BIN(UUID(), 1): the
  time-swapped v1 layout is required`. Node and clock-sequence bits are ignored. v1 on a text column is refused.
- **v7 text** must be lowercase canonical text (`019b...-....-7...-....-............`). The column collation must be
  case-insensitive (not `_bin`, not `_cs`), otherwise mixed-case hex sorts wrong:
  `uuid v7 on a text column needs a case-insensitive collation`. Rows are checked the same way: character 15 of the
  smallest value must be `7`.
- Bounds have a precision of 1 second, which is fine because the smallest interval is one second.

### DATE and DATETIME time zone

*Since 1.2.0.* The bounds of a `DATE` or `DATETIME` table are plain values with no zone, so by default
(`part_config.time_zone` NULL) "now" is `NOW()` in the session of whoever runs maintenance. The event scheduler, a cron
session and a manual call in zones that differ can then lay out different partitions at the same instant.
The option `time_zone` of `create_partition` pins the zone:

```sql
CALL partman.create_partition('app.events', 'created_at', '1 day', '{"time_zone": "+00:00", "premake": 4}');
```

- The value is a string of 1 to 64 characters: a fixed offset (`'+00:00'`), `'SYSTEM'` or a named zone
  (`'UTC'`, `'America/Sao_Paulo'`: these need the time zone tables). The server must accept it: an unknown zone is refused with
  `partman: unknown time_zone ...` and nothing is created. The session zone is left as it was.
- It is saved in `part_config.time_zone`. The initial partitions are computed with "now" in that zone, and
  `run_maintenance`, `run_maintenance_table`, `create_partition_time`, `drop_partition_time`, `partition_gap_fill` and the
  `show_*` procedures switch the session to it for that table and back, as for `TIMESTAMP` tables below.
  `part_log.logged_at` and `maintenance_last_run` stay in the caller's zone.
- The bounds stay plain local values of that zone: no conversion, `RANGE COLUMNS` and pruning are unchanged.
- Without the option nothing changes: NULL keeps following the session of each call (documented behaviour).
- Refused for a `TIMESTAMP` column (its zone is the session zone of the call, always stored) and for epoch, UUID and text
  columns. `dump_partitioned_table_definition` writes the option when it is set.
- Changing `part_config.time_zone` later does not move existing bounds; do it only with a rebuild.

### TIMESTAMP columns and time zones

*Since 0.5.0.* `RANGE COLUMNS` does not accept `TIMESTAMP`. A `TIMESTAMP` column is partitioned
`BY RANGE (UNIX_TIMESTAMP(col))` with integer bounds and `pmax VALUES LESS THAN (MAXVALUE)`
(`FLOOR(UNIX_TIMESTAMP(col))` for `TIMESTAMP(n)` with n > 0: the `UNIX_TIMESTAMP` of a fractional
column is a `DECIMAL`, which partitioning refuses). `partition_method` is `range_unix_timestamp`.

- The integers depend on a time zone. `create_partition` stores the session `time_zone` in
  `part_config.time_zone`. `run_maintenance`, `run_maintenance_table`, `create_partition_time`,
  `drop_partition_time`, `partition_gap_fill` and the `show_*` procedures set the session zone to it for
  that table and restore the caller's zone afterwards, also when the call fails. `part_log.logged_at` and
  `maintenance_last_run` stay in the caller's zone.
- Partition names are the dates of that zone (`p20261110`). Daily bounds are local midnights: with
  `'-03:00'` the bound of `p20261110` is `2026-11-11 03:00:00` UTC (1794366000). Around a DST change a day
  is 23 or 25 hours long, as it is for the clock on the wall. With an interval shorter than a day, the hour
  skipped in spring gets no partition (`p20260329_020000` in `Europe/Berlin`): the partition before it ends at
  the end of the gap, and the next one is named after the first local time that exists.
- A manual `p_until` is a local time in the zone of the table.
- `show_partitions` and the `partitions` view show the bounds as date-times in the zone of the table,
  not as integers. The view converts them from the session zone with `CONVERT_TZ`, so a named zone needs
  the time zone tables.
- **Named zones** (`'America/Sao_Paulo'`, `'Europe/Berlin'`) need the time zone tables
  (`mysql_tzinfo_to_sql`); RDS and Aurora have them, the official docker images do not. Fixed offsets
  (`'+00:00'`, `'-03:00'`) and `'SYSTEM'` need nothing. The tests use fixed offsets only.
- Changing the zone of a table that already has partitions does not move its bounds: set `time_zone`
  only together with a rebuild of the partitions.
- `UNIX_TIMESTAMP` has an upper limit: year 3001 on MySQL 8.0.28 and later (2038-01-19 before), 2038-01-19 on
  MariaDB before 11.5 and 2106 on MariaDB 11.5 and later. A bound past the limit is refused with "partman: boundary
  is outside the range of UNIX_TIMESTAMP". A bound at or before 1970-01-01 00:00:00 is not an error.

### Integer epoch columns

*Since 0.5.0.* With `{"epoch": "seconds"}` (or `milliseconds`, `microseconds`, `nanoseconds`) an integer
column is a time column: `partition_type` stays `time`, `partition_method` is `range_int_epoch`,
`RANGE COLUMNS(col)` and the integer bound of a partition is the Unix time of its upper boundary in that
unit. Boundaries and "now" (`UTC_TIMESTAMP()`) are always in UTC; the session time zone does not matter.
Naming, premake, retention, `infinite_time_partitions = 0` (`MAX(col)` converted), `pmax` repair, gap fill
and the manual procedures work as for `DATETIME`; `p_until` of `create_partition_time` is a UTC date-time.
Capacity: values up to the year 2100 are 4102444800 seconds, so `INT` (signed) is too small even for
seconds; `INT UNSIGNED` holds seconds, `BIGINT` holds every unit (nanoseconds up to the year 2262).

### Text time columns

*Since 0.7.0.* `{"text_format": "<name>"}` makes a `CHAR`/`VARCHAR` column that holds a time as text a time
column: `partition_type` is `time`, `partition_method` is `range_columns_text`, the layout is
`RANGE COLUMNS(col)` and the bound of a partition is the quoted string of its upper boundary. Every format is
fixed width and zero padded, so the string order of the values is their time order. Boundaries and "now" are in
the session time zone, as for `DATETIME`. `part_config.epoch` holds the key `text_<name>`.

| `text_format` | example | width (column at least) | smallest interval |
|---|---|---|---|
| `datetime` | `2026-11-10 12:00:00` | 19 | second |
| `date` | `2026-11-10` | 10 | day |
| `compact` | `20261110120000` | 14 | second |
| `iso8601` | `2026-11-10T12:00:00` | 19 | second |
| `yyyymmdd` | `20261110` | 8 | day |

Rules:

- Write values in exactly that format (fixed width, zero padded). MySQL does not check it: a string that does
  not match goes to the partition its string sorts into, which need not be the one of its time (`'2026-11-1
  08:00:00'` sorts as if it were later than `'2026-11-09 ...'`). Keep a `CHECK` constraint or validate in the
  application.
- Invalid data: `STR_TO_DATE` returns NULL for garbage. Maintenance reads `MAX(col)`, and a maximum that does not
  parse is treated as no data (the clock decides the premake). Retention uses the partition bounds, never the
  values.
- `text_format` cannot be combined with `epoch` or `uuid`, and needs a column at least as wide as the format
  (`partman: column is shorter than text_format datetime`). `date` and `yyyymmdd` accept intervals of a day or
  longer.
- A `CHAR`/`VARCHAR` column without the option is refused (`column type varchar is not supported`).
- pg_partman 5 takes a `time_encoder` and a `time_decoder` function for a text control column, so any format
  works there. mysql_partman has the same for an integer or `CHAR`/`VARCHAR` control column since 0.9.0, see [Custom encoder](#custom-encoder);
  this fixed set of formats needs no function.

### Custom encoder

*Since 0.9.0.* `{"time_encoder": "schema.function", "time_decoder": "schema.function"}` partitions by time a column
whose value is built from a time by your own function: a ULID, a snowflake id, a sortable key. `partition_type` is
`time`, `partition_method` is `range_columns_custom`, the layout is `RANGE COLUMNS(col)` and the bound of a
partition is what the encoder returns for its upper boundary (quoted for a `CHAR`/`VARCHAR` column, a plain integer
for an integer column). The names are stored in `part_config.time_encoder` and `part_config.time_decoder`.

- The encoder takes one instant (`DATETIME`, in UTC, whole seconds) and returns the control value of the first row
  that can belong to that instant. The decoder takes a control value and returns the instant it was built from;
  fractions of a second are cut. Both must be stored functions, `DETERMINISTIC`, with exactly one parameter, and
  must not return NULL.
- Both are checked at create time, with `partman: ...` errors: the pair is given together (`go together`); each name
  is `schema.function` of plain identifier characters (`must be schema.function`); each exists as a function (`is not
  a function`), is `DETERMINISTIC` (`must be DETERMINISTIC`) and takes one parameter (`must take one parameter`); the
  encoder returns an integer or, for text, 1 to 38 characters from `0-9 A-Z a-z _ . : -`; on five fixed instants from
  2000 to 2038 the bounds are strictly increasing (`not increasing`) and the decoder gives back the instant that was
  encoded (`round trip failed`). Text must increase both byte by byte and with letter case folded, so the order
  holds under a binary and under a case-insensitive collation. The check is a sample, not a proof: a function that
  breaks the order between those instants passes and rows then land in the wrong partition. Each of those values must
  also fit the control column: text no longer than the column, an integer inside the range of its type (`TINYINT`
  to `BIGINT`, signed or unsigned); otherwise the call is refused with `time_encoder value does not fit the column`.
  A later bound that does not fit still fails at the `ALTER TABLE`.
- *Since 1.3.0.* Both functions must be `SQL SECURITY DEFINER`, the default for a new function
  (`time_encoder must be SQL SECURITY DEFINER`, the same for `time_decoder`). An `INVOKER` function would run with the
  rights of the routine owner. The check runs at registration and again before every call. It is not atomic with the
  call, so the owner of the functions is trusted. A table with `INVOKER` functions fails in maintenance until the
  functions are recreated.
- An already partitioned table is adopted only when every bound but `MAXVALUE` decodes and encodes back to the same
  text (`does not match time_encoder`), so the dump of the table can re-create it.
- Maintenance, retention and `partition_data_proc` decode and encode through the functions (`_encode_time`,
  `_decode_value`, `_decode_bounds`). "Now" is UTC. `dump_partitioned_table_definition` writes both options.
- The views cannot call a function by name: `partitions` shows the bounds as stored (without quotes) and
  `status.premade` is NULL.
- Refused: adopting a table that has subpartitions (`cannot be adopted with options time_encoder and time_decoder`) and
  `partition_data_proc` with `"method": "stage"`.
- Untested with this method: new tables with subpartition options and gap fill. A function that reads tables or has side effects is the caller's risk (it is called once per
  partition per maintenance run, through dynamic SQL).
- The functions are called with the privileges of the routine owner; keep them in a schema the maintenance account
  can read (`EXECUTE`).

Example, a snowflake-style `BIGINT` (seconds since 2020-01-01 in the high bits):

```sql
CREATE FUNCTION app.snow_enc(p_t DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL
  RETURN TIMESTAMPDIFF(SECOND, '2020-01-01 00:00:00', p_t) * 4194304;
CREATE FUNCTION app.snow_dec(p_v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN TIMESTAMPADD(SECOND, p_v DIV 4194304, '2020-01-01 00:00:00');

CREATE TABLE app.events (id BIGINT NOT NULL, payload JSON, PRIMARY KEY (id));
CALL partman.create_partition('app.events', 'id', '1 day',
  '{"time_encoder": "app.snow_enc", "time_decoder": "app.snow_dec", "retention": "30 day"}');
```

A ULID-like sortable text works the same way: encode the Unix time as 8 characters of base 36 with
`LPAD(CONV(TIMESTAMPDIFF(SECOND, '1970-01-01 00:00:00', p_t), 10, 36), 8, '0')` and decode with
`TIMESTAMPADD(SECOND, CAST(CONV(p_v, 36, 10) AS UNSIGNED), '1970-01-01 00:00:00')` on a `VARCHAR(12)` column; digits
sort before upper case letters in a binary collation, so the text order is the time order. Test:
`tests/test-custom-encoder.sql`.

### Subpartitions

*Since 0.7.0.* There is no separate procedure: `create_partition` takes three options, all or none.

```sql
CALL partman.create_partition('app.events', 'created_at', '1 day',
  '{"premake": 4, "sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 8}');
```

| option | meaning |
|---|---|
| `sub_partition_method` | `"hash"` or `"key"`; MySQL allows only these two, one level, and the same count in every partition. `LINEAR` variants are not supported |
| `sub_partition_expr` | `hash`: an expression of columns, digits, `( ) , + - * / %` and spaces (`"id"`, `"id MOD 8"`). `key`: a column list (`"id"`, `"a,b"`; each column must exist) |
| `sub_partitions` | integer 1 to 1024 |

The subpartitions take MySQL's default names (`<partition>sp0`, `<partition>sp1`, ...). Everything the manager does
to a partition it does to its subpartitions: premake (`REORGANIZE` of `pmax`, or `ADD PARTITION` without it),
retention by `DROP`, gap fill, `create_partition_time`, `create_partition_id`, `drop_partition_time`,
`drop_partition_id`, `partition_data_proc`, `undo_partition`, `undo_partition_proc`, the dump.

- The 8192 limit counts subpartitions: `(partitions) * sub_partitions`. `status.partitions_left` and the
  checks in `create_partition`, maintenance, `create_partition_*` and gap fill use that count.
- `show_partitions`, `partitions` and `status` show one row per partition. `table_rows`, `data_bytes` and
  `index_bytes` are the sums over its subpartitions, and `status.partitions` does not count subpartitions.
- **`retention_keep_table = 1` is refused.** `EXCHANGE PARTITION` fails on a subpartitioned partition (error 1734).
  `create_partition` refuses an explicit `retention_keep_table: true` ("partman: retention_keep_table needs
  EXCHANGE, which MySQL refuses on subpartitions; use false"), the default for such tables is 0,
  `drop_partition_time` and `drop_partition_id` refuse `p_keep_table = 1`, and maintenance logs an error in
  `part_log` (action `retention`) when the setting was changed to 1 by hand, dropping nothing. To keep old data,
  dump it first (`bin/dump_partition.sh` works on a table, so use a plain copy) or raise `retention`.
- **Adoption.** `create_parent` / `create_partition` on a table that is already `SUBPARTITION BY HASH|KEY`
  reads the method, expression and count from `information_schema` and records them. The three options are
  refused in that call (the table is the source of truth), `LINEAR` subpartitioning is refused, and so is a
  layout where partitions have different counts.
- `dump_partitioned_table_definition` writes `SUBPARTITION BY <method>(expr) SUBPARTITIONS n` in the
  `partition_by` statement and no `sub_partition_*` option in the `create_partition` call; apply the first, and the
  second adopts the table.
- The `part_config` columns `sub_partition_method`, `sub_partition_expr` and `sub_partitions` hold the layout.
  Do not edit them.

### Data directory

*Since 0.7.0.* The option `partition_data_directory` places the partitions created from then on, by the manager or by
hand with `create_partition_*`:

| option | meaning |
|---|---|
| `partition_data_directory` | `DATA DIRECTORY = '<path>'` on every new partition, `pmax` included; the path must exist and be listed in the server's `innodb_directories` |

Partitions that exist keep their placement. With subpartitions the option is written on explicit
`SUBPARTITION` definitions (`<partition>sp0 ... spN-1`, the default names). The option is stored in
`part_config.partition_data_directory`, can be changed with `UPDATE`, and the dump carries it in the
`create_partition` options. MySQL's error for an unusable directory is passed through and nothing is created.

There is no per-partition `TABLESPACE` option: MySQL 8.0 and later refuse a general tablespace for a partitioned
table (`A partitioned table is not allowed in a shared tablespace`). Passing `partition_tablespace` gives the usual
`unknown option` error.

### create_partition_time, create_partition_id

*Since 0.4.0.*

```sql
CALL partman.create_partition_time(p_table, p_until);   -- p_until DATETIME
CALL partman.create_partition_id(p_table, p_until);     -- p_until BIGINT
```

Create every partition from the last bound up to the one that holds `p_until`, by
splitting `pmax` (or with `ADD PARTITION` when the table has no `pmax`, and one `VALUES IN` partition per id for
LIST layouts). Used to prepare for a backfill. Does nothing when the value is below
the last bound (the partition exists). Same rules as maintenance: `pmax` must be empty
or hold at most `pmax_repair_max_rows` rows (splitting copies them), and no more than
`max_partitions_per_run` partitions are made. It raises an error and creates nothing
when more are needed, when the table would pass 8192 partitions, when the layout is not
`..., pmax VALUES LESS THAN (MAXVALUE)`, or when the table is partitioned by the other
kind. These checks run before the first `ALTER TABLE`.

*Since 1.3.0.* The partitions are added in statements of at most 400. Each statement is atomic, the call is not. When
a later statement fails, the earlier partitions stay and the error says `<n> partitions kept, call again to resume`.
Call again to continue. Before each `ALTER TABLE` the call checks for long transactions, as maintenance does, and
raises `session <n> holds a metadata lock on the table in a long transaction` instead of queueing the statement.
Logged as `create_partition`. A table that is not
managed raises `partman: not managed: <table>`. A NULL `p_until` raises `partman: the value to create partitions
up to is required`. The call holds `partman.maintenance` and `partman_data_<id>` while it runs, and raises
`partman: partition_data_proc or undo_partition_proc has not finished on this table` when one of them is
unfinished (or `another partition_data_proc or undo_partition_proc is running for this table` while one runs).

## Maintenance

### run_maintenance

*Since 0.1.0.*

```sql
CALL partman.run_maintenance();
```

Maintains every table with `automatic_maintenance = 1`, in `maintenance_order`.
*Since 1.3.0.* A scheduler that calls `CALL partman.run_maintenance()` from cron sees a failed table only with the
setting `raise_on_error` `on` (see [part_settings](#part_settings)).
A failure while maintaining one table does not raise: it is logged as a `maintenance` row with status `error` (`errno N: message`), `maintenance_last_run` becomes NULL for that table, and the run continues with the next one. An error outside the per-table work, such as a failed lock or cursor statement, is raised to the caller after the lock is released. A server that is skipped (read-only, non-primary member) or a run that finds another one in progress does not raise either; it logs `skipped` or `skip` and returns. All rows of the call share one `part_log.run_id`. Pauses `maintenance_wait` seconds between tables (a larger value counts as 3600). Returns
immediately when the server is read-only (`read_only`, `super_read_only` or `innodb_read_only`, as on an Aurora
reader), or is a Group Replication member whose role in `performance_schema.replication_group_members` is not
`PRIMARY` (nothing is decided when that table is empty or unreadable), and the setting `skip_read_only` is `on`, logging one `skipped` row, or when another run is in progress (`skip`). A table is skipped, with a
`skipped` row naming the session id and its age, while a transaction older than `long_trx_threshold`
seconds holds a metadata lock on it (needs `performance_schema`; any failure of the check is silent
and the table is maintained). At the end it deletes `part_log` rows older than `log_retention_days`
(at most 10000 per run; `0` keeps everything), but not in a dry run, and not for `run_maintenance_table` of one table (with `p_table` NULL it purges like `run_maintenance()`).

*Since 1.1.0.* When the name of a `time` partition differs from the name its lower bound gives (a hand made `REORGANIZE PARTITION`, for example), the run logs one `maintenance` row with status `alert` and the message `partition name does not match its bound: <names>` (at most 400 characters of names). Nothing is renamed. The first partition has no known lower bound and is not checked, and a dry run does not report it.

ANALYZE returns a result set. Events discard it, but a client that calls maintenance must
accept multiple results (`CLIENT_MULTI_RESULTS`, on by default in the `mysql` client), or
MySQL raises error 1312.

### run_maintenance_table

*Since 0.1.0; `p_analyze` since 0.3.0.*

```sql
CALL partman.run_maintenance_table(p_table, p_analyze, p_dry_run);
```

Maintains one table regardless of `automatic_maintenance`; with `p_table` NULL it maintains every table with
`automatic_maintenance = 1`, like `run_maintenance()`, without a pause between tables (and with the `part_log` purge, unless it is a dry run). A table that
is not managed raises `partman: not managed: <table>`. With `p_dry_run = 1`
it writes the statements it would run to `part_log` with status `dry_run`,
returns them as a result set (`action`, `statement`, `message`), and changes nothing,
including `maintenance_last_run`. The result set also lists errors, alerts and a table skipped because
`partition_data_proc` or `undo_partition_proc` has not finished (`table skipped: ...`), so a table that will do nothing shows why. `p_analyze` overrides the analyze decision for
this call: `1` analyzes, `0` does not, `NULL` follows `part_config.analyze_new_partition`
and then the setting `analyze`. Other values of `p_analyze` are refused with `partman: analyze must be 0, 1 or NULL`; a `p_dry_run` other than 0, 1 or NULL is refused with `partman: dry_run must be 0, 1 or NULL`, before anything runs;
a `part_config.analyze_new_partition` outside 0 and 1 is ignored. A run of one table does not purge `part_log`.

### run_maintenance_proc

*Since 0.3.0.*

```sql
CALL partman.run_maintenance_proc(p_wait, p_analyze);
```

Same as `run_maintenance()` with explicit seconds to wait between tables (`p_wait` NULL = setting `maintenance_wait`, 0 = no pause, negative = 0, a larger value counts as 3600) and an
analyze override (as in `run_maintenance_table`). It purges `part_log` at the end, like `run_maintenance()`. Name kept for pg_partman familiarity.

### run_maintenance_schema

*Since 0.9.0.*

```sql
CALL partman.run_maintenance_schema(p_schema);
```

Same as `run_maintenance()`, limited to the tables of one schema that have `automatic_maintenance = 1`
(`p_schema` is the `table_schema` of `part_config`, compared as stored). Pause, lock, read-only checks, logging and the
`part_log` purge are those of `run_maintenance()`. It purges `part_log` rows older than `log_retention_days` at the end, at most 10000 rows per call. A schema without managed tables is not an error: nothing runs and
nothing is logged. `NULL` raises `partman: schema must not be NULL`. The events built by
`maintenance_event_definition` call it.

### maintenance_event_definition

*Since 0.9.0.*

```sql
CALL partman.maintenance_event_definition(p_options);
```

Returns one row with one column, `event_sql`: a complete `CREATE EVENT` statement for a maintenance event, to be
run by hand. The procedure never creates the event (`CREATE EVENT` cannot be executed from a stored procedure), so
it works on a server whose scheduler is off and needs no `EVENT` privilege. It is the equivalent of
`pg_partman_bgw.dbname` and `pg_partman_bgw.role`: one event per application schema, each with its own schedule
and DEFINER. Like the other inspection procedures it also fills `partman.partman_result`.

`p_options` is a JSON object or NULL (all defaults); a JSON null counts as not given. Unknown keys are refused.

| key | type | default | meaning |
|---|---|---|---|
| `schema` | string, 1 to 64 characters | NULL | NULL: the event calls `run_maintenance()` for every managed table. A schema: it calls `run_maintenance_schema('<schema>')` |
| `name` | string, at most 64 characters | `run_maintenance_event`, or `run_maintenance_<schema>` with a schema | name of the event in schema `partman` |
| `every` | string | `1 HOUR` | `<n> MINUTE`, `<n> HOUR` or `<n> DAY`, `n` from 1 to 999999 without leading zeros, unit in upper case |
| `definer` | string `user@host` | NULL | NULL: no DEFINER clause (the account that runs the statement). Otherwise `DEFINER = 'user'@'host'`, split at the last `@` |
| `enabled` | boolean | true | false adds `DISABLE`, so the event exists but does not run until `ALTER EVENT ... ENABLE` |

```sql
CALL partman.maintenance_event_definition('{"schema": "app", "every": "15 MINUTE", "definer": "maint@10.0.%"}');
```

```
CREATE DEFINER = 'maint'@'10.0.%' EVENT IF NOT EXISTS `partman`.`run_maintenance_app`
  ON SCHEDULE EVERY 15 MINUTE
  ON COMPLETION PRESERVE
  COMMENT 'mysql_partman: CALL partman.run_maintenance_schema()'
  DO CALL partman.run_maintenance_schema('app');
```

The event name is quoted as an identifier (backticks doubled); the schema, user and host are quoted as string
literals (quotes and backslashes doubled). `IF NOT EXISTS` makes a second run of the statement a no-op: to change an
existing event use `ALTER EVENT`. Errors: see [log_and_errors.md](log_and_errors.md#maintenance_event_definition-and-run_maintenance_schema).
The DEFINER account needs `EXECUTE` on the routines it calls (`partman.run_maintenance_schema`) and the privileges
`run_maintenance` needs. When both the default event and per-schema events exist, a table is maintained by each of
them; disable or drop `run_maintenance_event` (`ALTER EVENT partman.run_maintenance_event DISABLE`) when you move to
per-schema events. Overlapping runs are harmless: a run that finds the lock `partman.maintenance` taken logs one
`skip` row and returns.

### What a run does

For each table: verify the layout, check for blocking long transactions, check
`pmax`, premake, analyze, retention, the cold tier (only with `export_target`, see [Cold tier](#cold-tier)). See [architecture.md](architecture.md#maintenance-algorithm).

### Retention

Retention is off until `retention` is set in `part_config`.

| column | meaning |
|---|---|
| `retention` | time: an interval; id: an integer. A partition expires when its upper bound is at or below `NOW() - retention` (`UTC_TIMESTAMP()` for an epoch table) or `MAX(control) - retention` |
| `retention_keep_table` | 1: exchange the partition into a standalone table, then drop the empty partition. 0: drop the partition and its data |
| `retention_schema` | schema for the standalone tables; NULL = same schema |
| `retention_keep_index` | 0: drop secondary indexes on the standalone table; default 1. The primary key stays, and one index that starts with the `AUTO_INCREMENT` column when the primary key does not |

Standalone tables are named `<table>_<partition>`. When that is longer than 64
characters the name becomes `<table prefix>_<8 hex of SHA2('schema.table', 256)>_<partition>`,
cut to exactly 64: the hash keeps two long tables with the same prefix apart and is
the same on every run. The newest partition is never removed.

An archive table left by an interrupted run is handled by what it holds. An empty
one is reused (it is made plain with `REMOVE PARTITIONING` if needed). One with rows
while the partition is empty means the run stopped after `EXCHANGE`; only the
`DROP PARTITION` is left (with `retention_keep_index = 0` its secondary indexes are
dropped then too, when its columns match the table's). One with rows while the partition
also has rows is never overwritten: retention logs an `error` naming the table and the
partition, keeps the partition and goes on with the next one. Rename that table. Its
rows stay in it.

*Since 1.3.0.* An archive table that waits for a restore (mark `[partman:pending]`, see
[restore_partition](#restore_partition)) is not reused: retention logs an `error`. After an exchange
into an emptied restored table, retention removes the `[partman:restored]` mark, so the table is an
ordinary archive table again. Before each `DROP PARTITION` retention checks with a locking read that no
row arrived after the `EXCHANGE`. If one did, or the check cannot read the partition, the partition
is kept with an `error`. A short window remains between the check and the drop: stop writes to
expired ranges during archive retention.

A statement that fails for one partition (the archive name taken by a table of another
structure, an unknown `retention_schema`) is logged as an `error` and
retention goes on with the next expired partition, oldest first. A lock wait timeout stops the
archive retention of that table: the later partitions are left for the next run. A partition is dropped
only after its own `EXCHANGE`. The run counts as failed, so `maintenance_last_run` stays
NULL, and the next run retries the partitions that stayed.

`retention_keep_table = 1` uses `EXCHANGE PARTITION`, which MySQL refuses when the
table has columns added with `ALGORITHM=INSTANT`. Maintenance detects this and
logs an `alert`; rebuild the table once (`ALTER TABLE t ENGINE=InnoDB`, or an
online schema change tool) to clear it.

### run_analyze

*Since 0.4.0.*

```sql
CALL partman.run_analyze(p_table);
```

`ANALYZE TABLE` on the whole table; `p_table` NULL runs over every managed table.
Each statement is logged (`analyze`) with the table's `lock_wait_timeout` and retries.
ANALYZE sends its own result set (`Table, Op, Msg_type, Msg_text`) to the caller, one per
table. For one table, an error is raised when the statement fails or the table does not
exist (`partman: table does not exist: s.t`). For all tables, a failure is logged with
status `error` and the next table runs.

*Since 1.3.0.* With the setting `skip_read_only` `on`, nothing is analyzed on a read-only server or on a Group
Replication member that is not the primary. A call for one table raises `partman: server is read only (setting
skip_read_only is on); not analyzed`, or the `Group Replication member` message. A call for all tables returns one
row with an empty `Table`, `Msg_type` `note` and the reason, and logs nothing. Scheduled maintenance analyzes only the
partition that stopped being current (see What a run does), not the whole table.

### check_default

*Since 0.4.0.*

```sql
CALL partman.check_default(p_exact_count);
```

Returns one row per managed table that has rows in `pmax`:
`table_schema, table_name, row_count`. With `p_exact_count` 0 or NULL it only probes
for one row (`LIMIT 1`) and reports `row_count` 1, which is cheap on any size; with 1
it counts the rows of `pmax` exactly (reads all of them). Any other value is refused with `partman: exact_count must be 0, 1 or NULL`. An empty result means every
table is clean. A table without a `pmax` partition, one that is not partitioned, or one that no longer exists, is not
reported (errors 1146, 1049, 1735 and 1747 are skipped silently). Any other error, such as a lock
wait timeout, a deadlock or a missing privilege, is raised to the caller instead of being
hidden, so a table is never reported clean by accident. The name is pg_partman's; `pmax` is the MySQL counterpart of the default partition.

### partition_gap_fill

*Since 0.4.0.* A real run (not a dry run) holds the advisory lock `partman.maintenance`, like scheduled maintenance: while another session holds it the call waits up to the table's `lock_wait_timeout` and then raises an error.

```sql
CALL partman.partition_gap_fill(p_table, p_dry_run);
```

A `p_dry_run` other than 0, 1 or NULL is refused with `partman: dry_run must be 0, 1 or NULL`, before anything runs.

A RANGE table cannot have holes, but an adopted or hand-edited table can have a
partition that spans several intervals. This splits every such partition into
interval-sized pieces with `REORGANIZE PARTITION`. Pieces start at the lower bound
and step by the interval (time: calendar-aware; id: lower bound plus a multiple of
the interval); the last one ends at the old upper bound, so it can be shorter. The
first partition (no lower bound) and `pmax` are never split. Splitting a partition
with rows copies them and blocks writes to it; use the dry run first. Tables with a text
(`text_format`) or UUIDv7 control column are supported: the piece bounds are written in the format of the column.

A partition is refused, left as it is, with an `alert` in `part_log` (action
`gap_fill`) and a row in the result with `statement` NULL, when it holds more than
`pmax_repair_max_rows` rows, needs more pieces than `max_partitions_per_run`, would
take the table past 8192 partitions, or when a piece would take the name of another
partition. *Since 1.3.0.* A real run also refuses a partition while a transaction older than `long_trx_threshold`
seconds holds a metadata lock on the table. A failing statement raises an error.

Output: one row per statement or refusal, `action, statement, message`. With
`p_dry_run` 1 the rows are the statements that would run and nothing changes. Without
it the result set is not sent; read the rows from `partman.partman_result` (see
Conventions). Logged as `gap_fill`, with run_id NULL. A real run also holds `partman_data_<id>`; a real or dry
run raises `partman: partition_data_proc or undo_partition_proc has not finished on this table` while
`partition_data_proc` or `undo_partition_proc` is unfinished on the table.

## Inspection

All *since 0.4.0*, except `version`.

### show_partitions

```sql
CALL partman.show_partitions(p_table, p_order);   -- 'ASC' or 'DESC'
```

One row per partition, `pmax` included, ordered by position (`p_order` NULL is
`'ASC'`): `position, partition_name, lower_bound, upper_bound, table_rows, data_bytes,
index_bytes, is_current, is_pmax`. Bounds are text: dates for a time table (a date
alone for a DATE column), integers for an id table. The first partition has no lower
bound and `pmax` no upper bound (NULL). `table_rows` and the sizes are statistics.
`is_current` marks the partition that holds `NOW()` (time; `UTC_TIMESTAMP()` for epoch tables) or the highest id (id; the
first partition when the table is empty). `p_order` is case-insensitive; any other value raises `partman: order
must be 'ASC' or 'DESC'`.

### show_partition_info

```sql
CALL partman.show_partition_info(p_table, p_partition);
```

The same columns for a single partition. Raises `partman: partition not found` when
the table has no partition of that name.

### show_partition_name

```sql
CALL partman.show_partition_name(p_table, p_value);
```

For a value of the control column (a date or datetime string for a time table, an
integer for an id table): `partition_name, lower_bound, upper_bound, partition_exists`.
A value before the last bound belongs to an existing partition. A value in the range
of `pmax` gets the next partition on the grid that continues from the last bound, the
one `create_partition_time` / `create_partition_id` would create, with
`partition_exists` 0. On a `TIMESTAMP` table the value is matched the way the server stores it: a local
time that does not exist (the hour skipped in spring) gives the partition that starts after the gap, and a time in the repeated
hour of autumn gives the partition of its first instant. A value that is not a date or datetime (time table) raises `partman: value is not a valid
date or datetime`, and one that is not an integer (id table) raises `partman: value is not an integer`.
The result is also in `partman.partman_result`.

### dump_partitioned_table_definition

```sql
CALL partman.dump_partitioned_table_definition(p_table);
```

Returns three rows, `kind, statement`, that recreate the partitioning and its
management elsewhere, for example on a restored copy:

| kind | statement |
|---|---|
| `partition_by` | the bare ``PARTITION BY RANGE COLUMNS(`col`) (PARTITION `p` VALUES LESS THAN (...), ..., PARTITION `pmax` VALUES LESS THAN (MAXVALUE))`` clause with the bounds as stored (`RANGE (<expression>)` for `TIMESTAMP`, `TO_DAYS`, `TO_SECONDS` and `YEAR` tables, `LIST COLUMNS(`col`) ... VALUES IN (n)` for a LIST table); append it to the `CREATE TABLE`, or use it with `ALTER TABLE`, `gh-ost --alter` or `pt-online-schema-change --alter` |
| `create_partition` | `CALL partman.create_partition('schema.table', 'col', 'interval', '{options}');` with `premake` (at least 1, as `create_partition` requires), `automatic_maintenance`, `infinite_time_partitions`, `retention_keep_table` and `retention_keep_index` always, and `offset_id` (id), `date_trunc_interval`, `epoch`, `text_format`, `pmax` (only `false`), `list`, `uuid`, `retention`, `retention_schema`, `maintenance_order`, `partition_data_directory`, `datetime_string`, and `time_encoder` and `time_decoder` (*since 0.9.0*, `range_columns_custom` tables) when they are set. No `start_partition`: run it on a table that already carries the `PARTITION BY` clause. The subpartition layout comes from the table's `PARTITION BY` clause and has no option |
| `update_config` | `UPDATE partman.part_config SET ... WHERE table_schema = ... AND table_name = ...;` for the columns `create_partition` has no option for: `premake` (so a premake of 0 survives; `create_partition` itself needs at least 1), `pmax_repair_max_rows`, `max_partitions_per_run`, `lock_wait_timeout`, `lock_retries`, `lock_retry_sleep`, `long_trx_threshold`, `analyze_new_partition`, and `time_zone` for a `TIMESTAMP` table |

Raises `partman: not managed: <table>`, or `partman: table has no partitions: <table>`
for a table that is not partitioned. The result is also in `partman.partman_result`.

### check_unique

```sql
CALL partman.check_unique(p_table);   -- NULL = every managed table
```

Informative; nothing is scanned. MySQL forces the control column into every unique
key, so a key like `(id, created_at)` does not make `id` alone unique: the same value
can appear in several partitions, or under another control value, and nothing in
MySQL prevents it. One row per `PRIMARY` or `UNIQUE` key of the table:
`table_schema, table_name, key_name, key_columns` (in key order, comma separated),
`control_in_key` (1/0), `control_is_last` (1/0: the control column is the last column
of the key) and `note`. A key that is only the control column is unique across the
whole table. For any other key, look for duplicates yourself with a
`GROUP BY ... HAVING COUNT(*) > 1` on the columns of the key without the control
column. Counterpart of pg_partman's `check_unique_constraint.py`.

### version

*Since 0.2.0.*

```sql
SELECT partman.version();
```

A function with no arguments. Returns the installed release as `VARCHAR(16)`, for example `0.9.0`.

## Data movement

All *since 0.6.0*. The three paths to partition an existing table, in full, are in
[migrate_to_partman.md](migrate_to_partman.md).

### partition_data_proc

```sql
CALL partman.partition_data_proc(p_table, p_source_table, p_options);
```

Moves rows into a managed table in batches, one transaction per batch. It is
explicit and blocking for the session that calls it, and maintenance never starts
it.

- With `p_source_table` (`schema.table`): copies from a plain table with the same
  columns and a primary key. Rows are read in primary key order (a composite key
  included) by keyset pagination: each batch is `WHERE key > last key ORDER BY key
  LIMIT batch_size`, so the cost of a batch does not grow with the position. Before
  each batch the partitions it needs are created, so no row ever lands in `pmax`.
  This is how an existing table is partitioned without a long lock. The primary
  key of the source cannot have BINARY, VARBINARY, BLOB, FLOAT, DOUBLE, ENUM or SET
  columns (a clean refusal). The target may have any layout: time, id, epoch,
  `TIMESTAMP`, adopted `TO_DAYS`/`TO_SECONDS`/`YEAR`, uuid7 and LIST COLUMNS, with
  or without `pmax`.
- With `p_source_table` NULL: drains `pmax`. It finds the control value `batch_size`
  rows into `pmax` (or its last value), creates the partitions up to it with one
  REORGANIZE, and repeats until `pmax` is empty. Each slice is a blocking
  REORGANIZE of the rows it moves, so use a window; a smaller `batch_size` means
  smaller slices. Rows sharing one control value always go in the same slice. A
  table without `pmax` (including LIST COLUMNS) is refused.

| option | default | meaning |
|---|---|---|
| `batch_size` | 10000 | rows per transaction (a slice in the pmax mode), 1 to 10000000 |
| `batches` | NULL | stop after this many batches or slices; NULL = until done |
| `sleep` | 0 | seconds between batches, 0 to 3600 |
| `delete_source` | false | delete each batch from the source in the same transaction; needs a source table |
| `lock_wait_timeout` | the table's `lock_wait_timeout` | seconds, 1 to 3600, for the session while it runs |
| `order` | `'ASC'` | `'ASC'` copies by increasing primary key; `'DESC'` by decreasing primary key, so the highest keys (normally the newest rows) move first. Case-insensitive. `DESC` needs a source table: a pmax drain creates partitions upwards and is refused with `DESC`. Any other value is refused |
| `method` | `'reorganize'` | pmax drain only (*since 0.8.0*). `'reorganize'` is the blocking slices above; `'stage'` moves the rows through a staging table with row locks only, see below. Case-insensitive. Refused with a source table |
| `stage_table` | `<table>_pmax_stage` | name of the staging table, in the schema of the managed table; needs `method` `stage`. It must not exist when a drain starts |
| `allow_triggers` | false | `method` `stage` refuses a table with triggers, because they would fire for every row moved out and back; `true` accepts that |
| `analyze` | false | `true` runs `ANALYZE TABLE` on the managed table once, when the run has finished (*since 0.9.0*). It is not run when the run stopped by `batches` or failed; a later run that finishes does it. A failed `ANALYZE` is logged (`analyze`, `error`) and does not fail the move. Accepts `true`, `false`, `1` and `0`; anything else is refused. pg_partman's `p_analyze` defaults to true; here the default is false, so calls that do not pass the key behave as before |
| `batch_interval` | false | source table only (*since 0.9.0*; pg_partman's `p_batch_interval`). `true` makes one batch of all the source rows whose control value falls into one partition of the managed table (one time interval, or one id step), instead of `batch_size` rows. The oldest interval that still has rows goes first, or with `order` `'DESC'` the newest; an interval without rows is skipped and is not a batch, so `batches` counts intervals with rows (with it, pg_partman's `p_batch_count`). The partitions an interval needs are created first. `batch_size` is not used: passing it together with `batch_interval` is refused. Refused without a source table, with `method` `stage`, and on a time table whose control column is not `DATE`, `DATETIME` or `TIMESTAMP` (epoch, text and uuid columns). *Since 1.3.0.* The control column of the source is checked too: it must be an integer or decimal type for an id table, and `DATE`, `DATETIME` or `TIMESTAMP` for a time table (`option batch_interval needs an integer or date control column in the source; copy by rows`). A string column sorts `'10'` before `'5'`, so rows would be left behind. On an id table each value must be a whole number. Rows whose control value is `NULL` are not moved. Accepts `true`, `false`, `1` and `0`. The position records the start of the next interval, not a key, so a run resumes only with the same option: the other mode is refused |
| `ignored_columns` | NULL (none) | source table only (*since 0.9.0*; pg_partman's `p_ignored_columns`). A JSON array of column names, for example `["audit_user"]`. These columns are not copied, so the column of the managed table takes its default, and they may exist on one table only. Refused: a name found on neither table, the control column, a primary key column, and a value that is not an array of strings. Without the option both tables must have the same columns (`same columns needed`) |
| `max_threads_running` | NULL (off) | positive integer (*since 0.9.0*). Before each batch the server status `Threads_running` is read (`performance_schema.global_status` on MySQL, `information_schema.GLOBAL_STATUS` on MariaDB); while it is greater than the value the run sleeps 1 second and reads it again. A value that cannot be read counts as not exceeded |
| `max_history_length` | NULL (off) | positive integer (*since 0.9.0*). The same loop on the InnoDB history list length (`information_schema.INNODB_METRICS`, `trx_rseg_history_len`). A value that cannot be read (no row) counts as not exceeded |
| `max_applier_queue` | NULL (off) | positive integer (*since 0.9.0*). The same loop on the Group Replication applier queue: the largest `COUNT_TRANSACTIONS_REMOTE_IN_APPLIER_QUEUE` in `performance_schema.replication_group_member_stats`, visible from the primary. MySQL only: on MariaDB the value is not read, and on a MySQL server without Group Replication the table is empty; both count as not exceeded |
| `dry_run` | false | *since 1.1.0*. `true` returns the plan in `partman_result` (rows `action`, `statement`, `message`: what would move, in how many batches, the staging table and the REORGANIZE for a pmax drain) and logs one `partition_data` row with status `dry_run`. It moves nothing, creates nothing and sets no marker |
| `max_wait` | 60 | seconds, 0 to 86400 (*since 0.9.0*): the longest one pause may last. When the load is still over a limit after that long, the run stops before it moves the batch, keeps its position and logs `paused: <status> <value> > <limit> for <n> s, run stopped` (`partition_data`, `ok`), for example `paused: Threads_running 12 > 5 for 60 s, run stopped` `paused: history list length 900 > 500 for 60 s, run stopped` or `paused: applier queue 900 > 500 for 60 s, run stopped`; call again to resume. `0` stops at once, without sleeping. The external throttle flag (see `throttle_set`) is read before every batch whatever limits are given and pauses the run the same way, logging `paused: throttled: <reason> for <n> s, run stopped`, so `max_wait` is valid without a limit, and without it the 60 seconds apply to the flag too |

The stage method (*since 0.8.0*, opt-in) has two phases. In phase `out` each batch
is moved from `pmax` into the staging table (`CREATE TABLE ... LIKE`, then `REMOVE
PARTITIONING`) by `INSERT ... SELECT` and `DELETE` of the same keyset page, one
transaction, so only the rows of the batch are locked. When `pmax` is empty, phase
`in` begins: each batch is read from the staging table in order, its partitions are
created with `REORGANIZE PARTITION pmax` (pmax is empty then, so it is quick), and
its rows are inserted into the table and deleted from the staging table. At the end
the staging table is dropped. The cost is that the rows are missing from the table
between their two moves, so reads see a gap while the drain runs; writes to the table
meanwhile are allowed, and a key written twice fails the batch that copies it back.
The table needs a primary key that can be paged, as for a source table. The
position holds `method`, `phase` (`out` or `in`), `stage`, `key`, `rows` and
`rows_in`. A resume must pass the same `method` (and the same `stage_table` if any);
the other method is refused.

With `DESC` each batch is `WHERE key < last key ... ORDER BY key DESC`. The first
batch creates every partition up to the newest row, the later ones need none.
Newest first is a property of the primary key, so it holds when the key grows with
time (an auto-increment id or a key that starts with the control column).

An unknown option is refused (`partman: unknown option ...`). Asynchronous replica lag is not
visible from the source in SQL: a watcher sets the external throttle flag instead (see [throttle_set](#throttle_set-throttle_clear-throttle_status)), and the run pauses while it is on.
`max_threads_running` and `max_history_length` pause on the load of the source server only; `max_applier_queue`
sees the replicas only under Group Replication.

While a run is not finished, `part_config.partition_data_in_progress` is 1 and
`partition_data_position` holds the last key, the order and the rows copied. The marker stays
after an error or a stop by `batches`: call the procedure again with the same
arguments (the same `order` too: a different one is refused) to resume where it left off. A batch that fails is rolled back whole. A
run for another source, or in the other mode, is refused until the first one is
finished. Scheduled maintenance skips the table meanwhile (log action
`maintenance`, status `skipped`), and `undo_partition`, `undo_partition_proc` are
refused. Only one run per table at a time (`GET_LOCK`).

*Since 1.1.0*, `partition_data_proc` called again over a source it already finished is idempotent: when the target already holds the first row of the source (in paging order) and the source keeps its rows, the call skips the keys the target holds and copies only the rows that are new, so there is no duplicate-key error and no stuck marker. With `delete_source`, or a target that lacks the first row, a duplicate key is still an error.

Log action `partition_data`: `started`, one row per batch or slice, `resumed after
N rows`, `stopped after N batches`, `paused: ..., run stopped` (see `max_wait`), `done: N rows` or `done: pmax is empty` (with
`method` `stage`: `phase out done`, batches `staged` and `copied back`, and `done: pmax is
empty, N rows moved through <staging table>`), and an `error` row. With `analyze` true, the `ANALYZE TABLE`
statement is logged as action `analyze` after the `done` row.

### partition_data_async

```sql
CALL partman.partition_data_async(p_table, p_options);
```

*Since 0.9.0.* The counterpart of pg_partman's `partition_data_async`: it queues a drain of `pmax` that a background
job works off, so the caller does not wait for it. It checks that the table is managed and that `p_options` is a JSON
object or NULL, refuses a second pending or running job for the same table, inserts a `pending` row into
[part_async_queue](#part_async_queue) and returns one row, `job_id` and `status` (`pending`), as a result set and
in the temporary table `partman.partman_result`.

`p_options` takes the options of [partition_data_proc](#partition_data_proc) that apply to a drain of `pmax`: `batch_size`,
`batches`, `sleep`, `lock_wait_timeout`, `method`, `stage_table`, `allow_triggers`, `analyze`, `max_threads_running`,
`max_history_length`, `max_applier_queue` and `max_wait`. The call refuses, when the job is queued, a bad option value, a bad
combination of options, a table with `has_pmax = 0`, and `method` `stage` on a table with a custom encoder. A
condition found only by the run, such as an existing staging table or triggers without `allow_triggers`, fails the
job. Options that need a source table (`delete_source`, `order`, `batch_interval`) are refused as unknown.

Who works the queue:

- The event `partman.partition_data_async_event` calls the internal procedure `_async_worker` every minute. It is
  created `DISABLED`, so nothing runs until the owner enables it:
  `ALTER EVENT partman.partition_data_async_event ENABLE;`. A reinstall keeps the status you set.
- `CALL partman.partition_data_async_run();` does one tick in your own session. Use it where the event scheduler is
  off (some managed services) or from cron.

One tick takes `GET_LOCK('partman.async_worker', 0)` (and returns at once when another worker holds it), picks the
`pending` job with the fewest `runs`, the oldest first on a tie (or a `running` one left by a worker that died), marks it `running`, adds 1 to `runs` and calls
`partition_data_proc` on the table with the stored options. Taking over a `running` job adds 1 to `resumes`; a
`running` job found with `resumes` at 3 (a worker stopped during it 4 times: server restart, killed session) is set
`failed` without a new run, with the reason in `message` and an `error` row in `part_log`, so a job that brings the
server down is not run forever. Queue it again with `partition_data_async` once the cause is fixed. When `partition_data_proc` returns with
`partition_data_in_progress` still 1 (it stopped by `batches` or `max_wait`) the job goes back to `pending` and the next
tick resumes it; when the flag is 0 (`pmax` is empty) the job is `done` and `finished_at` is set. An error sets the job
`failed` with the error text in `message` (and an `error` row in `part_log`); the lock is released on every path. One
job per tick. A job without `batches` drains the whole of `pmax` in one tick, which can take longer than the event
interval; the next execution of the event does not overlap it. Give the job `batches` (and `sleep`) to work in small
steps.

The rows are moved by the same code as a direct call, so everything in `partition_data_proc` holds: each slice blocks
writes to the table while it runs (`method` `reorganize`), and maintenance skips the table meanwhile. Logged as
`partition_data` (`async job N queued`, `run started`, `done`, `cancelled`, `failed`) in addition to the rows of
`partition_data_proc`. There is no view; query the table:

```sql
SELECT id, table_schema, table_name, status, runs, requested_at, finished_at, message
  FROM partman.part_async_queue ORDER BY id DESC LIMIT 10;
```

### partition_data_async_cancel, partition_data_async_run

```sql
CALL partman.partition_data_async_cancel(p_job_id);
CALL partman.partition_data_async_run();
```

*Since 0.9.0.* `partition_data_async_cancel` takes the id that `partition_data_async` returned. A `pending` job becomes
`cancelled` at once. A `running` job is marked `cancelled` too: the worker is inside `partition_data_proc`, which ends
the run it is in (bound it with `batches` or `max_wait`) and then leaves the job `cancelled`. Rows already moved stay
moved, and a drain that stopped keeps its position, so `partition_data_proc` on the table resumes it. An unknown id, or
a job that is already `done`, `failed` or `cancelled`, is refused.

`partition_data_async_run` runs `_async_worker` once, as described under [partition_data_async](#partition_data_async).
It returns nothing, and it is a no-op when the queue is empty or another worker holds the lock.

### throttle_set, throttle_clear, throttle_status

*Since 0.9.0.* The external throttle flag pauses `partition_data_proc` and `undo_partition_proc` while the asynchronous replicas lag. A source cannot read the lag of its async replicas in SQL, so the flag is kept on the source and set by whatever watches the replicas (a cron script, an orchestrator hook), as gh-ost's throttle flag and freno do. `bin/throttle_on_replica_lag.sh` is an example. The flag is one row of `part_throttle`.

```sql
CALL partman.throttle_set('replica db2 lag 45 s > 30', 120);   -- on, for 120 seconds
CALL partman.throttle_set('maintenance window', NULL);         -- on, until throttle_clear
CALL partman.throttle_clear();                                 -- off
SELECT partman.throttle_status();                              -- 'off', 'on: <reason>, until <time> UTC'
```

| routine | meaning |
|---|---|
| `throttle_set(p_reason, p_seconds)` | turns the flag on, or replaces its reason and expiry. `p_reason` must not be empty or NULL. `p_seconds` is 1 to 31536000: the flag expires that many seconds from now, so a watcher that dies cannot block moves for ever; NULL = until `throttle_clear`. Errors: `throttle_set needs a reason`, `throttle_set seconds must be from 1 to 31536000 or NULL` |
| `throttle_clear()` | turns the flag off (deletes the row); nothing happens when it is off |
| `throttle_status()` | a function returning one line: `off`, `off (expired: <reason>)`, `on: <reason>` or `on: <reason>, until <time> UTC` |

Before each batch `partition_data_proc` and `undo_partition_proc` read the flag, whatever limit options are given, and before any load limit. While it is on they sleep 1 second and read it again, for up to `max_wait` seconds (default 60, the same rule as for `max_threads_running`; `max_wait` needs no limit option). When the flag is still on after that, the run stops before the batch, keeps its position and logs `paused: throttled: <reason> for <n> s, run stopped`; call again to resume. A flag that is off, or expired (`expires_at` not after now), never pauses. The flag fails closed: when `_load_check` cannot read it (an error, for example `part_throttle` missing after a partial upgrade or a lost privilege) it reports `throttled: the throttle flag cannot be read` and the run pauses, instead of treating the flag as off; the other limits keep their rule that an unreadable value counts as not exceeded. Reasons longer than 200 characters are cut in that message. `throttle_set` and `throttle_clear` are operator routines: any account with `EXECUTE` on `partman.*` can call them. `EXECUTE` on `partman` is administrator access (see [bin/create_definer.sql](#bincreate_definersql)): do not grant it to application accounts. `bin/throttle_on_replica_lag.sh` only changes the flag it owns (reason starting with `throttle_on_replica_lag: `), see its section. Scheduled maintenance (`run_maintenance`) does not read the flag: it creates and drops partitions, it does not move rows in batches.

### Partitioning an existing table

Three supported paths, all in [migrate_to_partman.md](migrate_to_partman.md):

1. Offline, one statement: `create_partition(..., '{"allow_copy": true}')`. The
   first partition starts at the day of the oldest row (or `start_partition`) and
   the last one is `premake` past the newest row. More than 8191 partitions is
   refused.
2. Online with mysql_partman only: new partitioned table, `partition_data_proc`,
   `RENAME TABLE` swap.
3. Online with gh-ost, pt-online-schema-change or spirit, using the clause from
   `dump_partitioned_table_definition`, then `create_parent` to adopt the result.

### convert_verify

*Since 1.1.0.*

```sql
CALL partman.convert_verify(p_source, p_new, p_options);
```

Compares a plain table that is being converted (`p_source`, the one that becomes `<t>_old`) with the managed, partitioned table that is filled from it (`p_new`): the row count and a row checksum (`SUM` of the `CRC32` of the columns over each side). It only reads: no table and no `part_config` row changes. One `part_log` row, action `convert_verify`, status `ok` or `error`.

| option | default | meaning |
|---|---|---|
| `checksum` | true | also compare the checksum; false compares the counts only |
| `checksum_columns` | the first 16 columns of `p_source` | JSON array of 1 to 64 column names to checksum |
| `where` | NULL | a condition applied to both tables, up to 2000 characters, for example `"created_at < '2026-11-14'"` to compare only the part copied up to D-1 while the source still takes writes |
| `strict` | true | raise `partman: verification failed: ...` when the two sides differ; false only returns the result |

Result set and `partman.partman_result`, one row: `rows_source`, `rows_new`, `checksum_source`, `checksum_new` (NULL without checksum), `ok` (1 or 0), `message`. Refused: the same table twice, a `p_new` that is not managed, a missing table, tables whose columns differ.

### convert_cutover

*Since 1.1.0.*

```sql
CALL partman.convert_cutover(p_table, p_new, p_options);
```

Day D of converting a large plain table into a partitioned one. `p_table` is the plain table that takes the traffic; `p_new` (`<t>_new`, managed, partitioned, filled up to D-1 by `partition_data_proc`) replaces it. In one call: validate, raise the `AUTO_INCREMENT` of `p_new`, swap the names with one atomic `RENAME TABLE` (`p_table TO <t>_old, p_new TO p_table`; no `LOCK TABLES`, so it runs on MySQL and MariaDB alike), copy the tail (the rows of `<t>_old` whose key `p_new` did not hold before the `RENAME`; idempotent), verify with the checks of `convert_verify` (strict, over the rows up to the highest key of `<t>_old`) and move the `part_config` row of `p_new` to the final name. Every step is in `part_log`, action `convert_cutover`.

The tail starts at the highest first primary key column of `p_new` only when that column is the `AUTO_INCREMENT` column of the plain table. Otherwise (a UUID, `(tenant_id, id)`) it looks at every key, so a row written with a lower key is carried too. The keys that `p_new` held before the `RENAME` are saved in a temporary table, so a row deleted from the live table after the swap is not inserted again. The routine owner needs `CREATE TEMPORARY TABLES` on the schema, and the server needs temporary disk space for those keys. When the first column is not `AUTO_INCREMENT`, every key is read, and the time of that read is added before the `RENAME`.

With `pre_verify` on, the call compares the rows below the highest key of `p_new` before the swap and stops when a row is missing from `p_new`. With `pre_verify` false, the tail carries it. *Since 1.3.0.* A row that is in `p_new` and no longer in `p_table` also stops the call before the swap. With `pre_verify` false, or when the row is deleted just before the swap, the call fails after the swap instead. The rows stay, `part_log` has their number and the first 10 keys, and the final comparison is not made.

With `autocommit = 0` in your session, run `COMMIT` after the call. Without it, a disconnect rolls the tail back while the names stay swapped, and the next call says that the conversion did not finish.

The `part_config` row follows the live table: it is renamed right after the `RENAME`, before the tail, and keeps that name when the tail or a later check fails. When the first primary key column does not grow with inserts, the application can insert a low key after the swap. That key falls inside the verified range, so the call reports a difference in the row count. `part_config` is already correct.

The counter is raised before every attempt of the `RENAME`. If the plain table handed out ids past the raised counter, the call fails with `id collision, ids <first> to <last> of <t>_old may be reused in <t>`: compare that id range in both tables. A column that is generated in one table and not in the other is refused. `INVISIBLE` columns are copied.

Refused before anything changes (`partman: ...`): `p_new` not managed or not partitioned; both names in `part_config` (*Since 1.3.0.*); a `partition_data_proc` or undo not finished; `p_table` already partitioned; a foreign key on or to `p_table`; different columns; no primary key; an `<t>_old` that exists or whose name is longer than 64 characters; tables in two schemas. A call after the conversion is done says `already converted`. *Since 1.3.0.* After a call that stopped behind the `RENAME`, it says `names are swapped, but that call did not finish`: keep the old table and see [the error reference](log_and_errors.md).

| option | default | meaning |
|---|---|---|
| `dry_run` | false | validate, then return the plan and the statements without running them; takes no lock |
| `pre_verify` | true | before the swap, compare `p_table` and `p_new` below the watermark (the highest key already in `p_new`) and stop when they differ; false skips it, for tables so large that `convert_verify` ran beforehand |
| `auto_increment_margin` | 1000 | the counter of `p_new` goes to at least `max(id of p_table) + margin`, and at least the counter of `p_table`, before the `RENAME`; 0 to 1000000000000 |
| `batch_size` | 10000 | rows per tail batch, 1 to 1000000, also when the first key column has few distinct values |
| `lock_wait_timeout` | the table's `lock_wait_timeout` | seconds for the `ALTER` and the `RENAME`, 1 to 3600. A transaction that holds a metadata lock on `p_table` makes the `RENAME` wait; after that time (and `lock_retries` tries, `lock_retry_sleep` apart) the call stops with both names and all data as they were |
| `old_name` | `<t>_old` | name for the old table, 1 to 64 characters, different from both table names |
| `rollback` | false | undo a conversion: the partitioned table and the old table swap back in one `RENAME`, the rows inserted into the partitioned table meanwhile are copied to the plain one, and the `part_config` row is named `p_new` again. Updates and deletes made on the partitioned table are not copied back (deleted rows reappear), and the call reports the difference as an error; `<t>_new` keeps the partitioned data. When the copy back fails, `rollback` cannot run again: copy the rows by hand. Call it with the same two names: `convert_cutover('s.t', 's.t_new', '{"rollback": true}')` |
| `copy_back` | true | rollback only: copy the rows inserted meanwhile |

After the `RENAME`, a failure (the tail, the verification) leaves the names swapped and says so; the rollback call restores them. A failure before the `RENAME` changes no name. The call takes `GET_LOCK('partman.maintenance')`, so scheduled maintenance never works on the tables in between, and `GET_LOCK('partman_data_<id>')`, so no `partition_data_proc` runs; a dry run takes neither. Result set and `partman.partman_result`, one row per step: `step`, `action`, `statement`, `message`. Walk-through: [migrate_to_partman.md](migrate_to_partman.md).

## Cold tier

*Since 1.1.0.* Hot is the partition of the managed table, warm is the archive table that retention keeps (`retention_keep_table = 1`), cold is a file or an object written by the routines below. Guide with examples: [tiered_storage.md](tiered_storage.md); reasoning: [design_tiered_storage.md](design_tiered_storage.md). Set `part_config.export_target` (and optionally `export_format`, `export_warm_retention`) and `run_maintenance` exports the archive tables after retention and drops the verified ones once they are older than `export_warm_retention`. Nothing is dropped before the manifest row ([part_export](#part_export)) is `verified` with equal row counts.

### export_partition

```sql
CALL partman.export_partition(p_table, p_partition, p_options);
```

Exports one partition. The source is its archive table when it exists, else the live partition. On Aurora MySQL the target is `s3-<region>://bucket/prefix` and the statement is `SELECT ... INTO OUTFILE S3` (object `<prefix>_<partition>`; `FORMAT CSV HEADER` or `FORMAT TEXT`). On MySQL and MariaDB the target is `file:///dir/prefix` and the statement is `SELECT ... INTO OUTFILE` (file `/dir/prefix_<partition>.csv` or `.txt`, inside `secure_file_priv`); a `file:///` export has no header line. It counts the rows first, compares the count with `ROW_COUNT()` of the export and writes the manifest: equal is `verified`, otherwise (or on a server error such as a missing privilege) `failed` with the error. It never drops anything and takes `GET_LOCK('partman.maintenance')` (not on a dry run).

| option | default | meaning |
|---|---|---|
| `target` | `part_config.export_target` | where to write; `s3-<region>://...` or `file:///...`, up to 512 characters |
| `format` | `part_config.export_format` | `csv` or `text` |
| `dry_run` | false | return the statement, write nothing, leave the manifest alone |
| `overwrite` | false | replace the manifest row of this partition and format (on S3 also `OVERWRITE ON`); without it an existing row is refused. On `file:///` the server itself refuses to write over an existing file, which is a `failed` row |

*Since 1.3.0.* An archive table is refused when it was created by `restore_partition` (`cannot export a restored table: remove [partman:restored] from its comment first`). A table with `INVISIBLE` columns is refused, archive or live (`cannot export a table with INVISIBLE columns, SELECT * leaves them out: make them VISIBLE`). On a `file:///` target, when the archive table is exported after a live-partition export of the same format, the file name ends in `.archive.<ext>`, so the earlier file is not overwritten.

A failed export is not an error of the call: read `part_export` or the result. Result set and `partman.partman_result`, one row: `action`, `statement`, `message` (`verified`, the error text, or NULL on a dry run). Log action `export`.

### export_pending

```sql
CALL partman.export_pending(p_table);
```

Exports every archive table that has no `verified` manifest row yet, for one managed table or, with NULL, for every managed table with `export_target` set, using that table's `export_target` and `export_format`. It looks at archive tables only: exporting a live partition is an explicit `export_partition`, and a `verified` row of a live-partition export does not stop the later export of the archive table. It skips restored tables (`[partman:restored]`) and the `_mpmold` tables of `restore_partition`. A table with `INVISIBLE` columns fails. A manifest row of an earlier failed try is replaced. A failed export is logged and does not stop the next ones. Holds `GET_LOCK('partman.maintenance')` for the run (waits `schema_lock_wait` seconds, at most 3600, then raises). Result set and `partman.partman_result`, one row per export: `action`, `statement`, `message`.

### record_export

```sql
CALL partman.record_export(p_table, p_partition, p_options);
```

Registers an export made outside the server (`bin/export_parquet.sh`): it writes the manifest row of the partition and format and exports nothing. The `rows` the client reports are compared with `COUNT(*)` of the source (the archive table when it exists, else the live partition): equal is `verified`, otherwise `failed` with the difference. A row of the same partition and format is replaced.

| option | default | meaning |
|---|---|---|
| `rows` | required | rows the client wrote, an integer of 0 or more |
| `target` | `part_config.export_target` | where the client wrote them |
| `format` | `part_config.export_format` | 1 to 8 lower case letters or digits, for example `parquet` |

Result set and `partman.partman_result`, one row: `action`, `statement` (NULL), `message` (`verified` or the reason).

### restore_partition

```sql
CALL partman.restore_partition(p_table, p_partition, p_options);
```

Brings a cold partition back as a warm one. It reads the `verified` manifest row of the partition (format `csv` or `text`), creates the archive table `<table>_<partition>` (the name retention uses) like the managed table without partitioning, in `restore_schema`, else `retention_schema`, else the schema of the managed table, loads the files and compares `COUNT(*)` with `rows_exported`. The statement is `LOAD DATA FROM S3 PREFIX '<uri>.part_'` for an `s3-<region>://` URI (with `IGNORE 1 LINES` for csv; never run against Aurora, only `dry_run` is tested) and `LOAD DATA INFILE '<file>'` for `file:///`, with `CHARACTER SET utf8mb4`. A Parquet export is refused: the server cannot read it. It does not change the managed table or `part_export`, and takes `GET_LOCK('partman.maintenance')` (not on a dry run).

*Since 1.3.0.* The new table gets `[partman:restored][partman:pending]` in its comment. `[partman:pending]` is removed when the row count matches. `[partman:restored]` stays: warm drop and `export_pending` skip the table, `export_partition` refuses it, and you drop it by hand. Retention removes the mark only when it exchanges a partition into the emptied table.

MariaDB loads inside the call. MySQL refuses `LOAD DATA` inside a routine (error 1295): the call leaves the empty table and returns the statement with the message `pending: run the statement with the client, then call restore_partition with {"verify": true}` (log status `skip`); the client runs the statement and calls again with `{"verify": true}`, which counts the table and finishes. The code takes this path on any error 1295 at the load.

| option | default | meaning |
|---|---|---|
| `target` | `target_uri` of the manifest row | where the files are; `s3-<region>://...` or `file:///...`, up to 512 characters |
| `restore_schema` | `part_config.retention_schema`, else the managed table's schema | schema of the new table, up to 64 characters; it must exist |
| `replace` | false | replace an existing archive table: it is renamed `<name>_mpmold` (a name longer than 57 characters is cut and hashed), dropped when the count is right, put back on a failure. Without it an existing table is refused. While the `_mpmold` table exists, only a `verify` call is accepted. A table with `INVISIBLE` columns is not replaced |
| `allow_live` | false | restore although the partition still exists in the managed table |
| `dry_run` | false | return the statement, create nothing, no lock |
| `verify` | false | second step after `pending`; cannot be combined with `dry_run`; skips the creation and the load |

When the count differs from the manifest, or the server refuses the load, the table created by the call is dropped, a replaced table is put back and the call fails (`restore row count differs`, `restore failed errno <n>`); nothing partial stays. Result set and `partman.partman_result`, one row: `action` (`restore`), `statement` and `message` (`restored: <n> rows`, the `pending: ...` text, or NULL on a dry run). Log action `restore`, statuses `ok`, `dry_run`, `skip` and `error`. Guide: [tiered_storage.md](tiered_storage.md#restore).

### Warm drop in maintenance

After the export, `run_maintenance` drops an archive table (log action `export_drop`) only when its manifest row is `verified` with `rows_table = rows_exported`, `finished_at` is older than `export_warm_retention`, the table still exists and its `COUNT(*)` still equals the manifest. Otherwise the table stays and an `export_drop` `alert` is logged. A restored table (`[partman:restored]`) is never dropped. A table with `INVISIBLE` columns is kept: the manifest row becomes `failed` and the `alert` tells you to make the columns `VISIBLE`, remove the old export file and export again. A bad `export_warm_retention` (not `'<n> <unit>'`, or n below 1) is an `alert` and drops nothing. A failure in the export or the drop is logged and does not stop the other tables. `run_maintenance_table` with `p_dry_run` logs what would be exported and dropped.

## Destruction

### undo_partition

*Since 0.6.0.*

```sql
CALL partman.undo_partition(p_table, p_keep_config);
```

`ALTER TABLE ... REMOVE PARTITIONING`: one blocking table copy, all rows kept.
Removes the table from `part_config` unless `p_keep_config = 1`. Refused when the
table is not partitioned or while `partition_data_proc` or `undo_partition_proc`
is unfinished. A `p_keep_config` other than 0, 1 or NULL is refused with
`partman: keep_config must be 0, 1 or NULL`, before anything changes (the table stays
partitioned and the `part_config` row stays). Log action `undo`.

### undo_partition_proc

*Since 0.6.0.*

```sql
CALL partman.undo_partition_proc(p_table, p_target_table, p_options);
```

Batched alternative: moves rows from the managed table into an unpartitioned
`p_target_table` (same columns, a primary key, `schema.table`), oldest partition
first and in primary key order inside a partition, deleting each batch from the
partition in the same transaction. A batch never spans two partitions. No
partition is dropped on the way. At the end `REMOVE
PARTITIONING` runs on the empty table and the `part_config`
row is deleted, so the disk space is freed at the end of the run. A NULL target is accepted for an empty table and just removes the
partitioning.

| option | default | meaning |
|---|---|---|
| `batch_size`, `batches`, `sleep`, `lock_wait_timeout` | as in `partition_data_proc` | |
| `ignored_columns` | NULL (none) | *since 0.9.0*. As in `partition_data_proc`: a JSON array of column names that are not moved, so the target's column takes its default. No effect when the table has no rows |
| `delete_source` | true | the only accepted value: undo moves the rows out |
| `keep_partitions` | false | true: do not remove the partitioning; the table stays partitioned and empty, only unmanaged |
| `max_threads_running`, `max_history_length`, `max_applier_queue`, `max_wait` | as in `partition_data_proc` | *since 0.9.0*. The load is read before each batch; a pause longer than `max_wait` stops the run before the batch, as `batches` does, keeps `undo_in_progress` and logs `paused: ...` (`undo`, `ok`); call again to resume. The external throttle flag (see `throttle_set`) also pauses the run; `max_wait` is valid without a limit |

`undo_in_progress` stays 1 until the run finishes, also after an error or a stop by
`batches`; run it again to resume. With `"dry_run": true` (*since 1.1.0*) the call returns the plan in `partman_result`, moves nothing, marks nothing and logs one `undo` row with status `dry_run`. Maintenance skips the table meanwhile. Stop the
writers first: the table is checked for rows before and after `REMOVE PARTITIONING`. A late row stops the run with
`rows arrived while moving`. The row and the `part_config` row are kept, and the table may already be
unpartitioned. With `keep_partitions` false, run the call again to move the row. The data of
the target is not checked: rows already there with the same key fail the batch.
Log action `undo`.

### drop_partition_time, drop_partition_id

*Since 0.4.0.* A real run (not a dry run) holds the advisory lock `partman.maintenance`, like scheduled maintenance: while another session holds it the call waits up to the table's `lock_wait_timeout` and then raises an error.

```sql
CALL partman.drop_partition_time(p_table, p_retention, p_keep_table, p_retention_schema, p_dry_run);
CALL partman.drop_partition_id(p_table, p_retention, p_keep_table, p_retention_schema, p_dry_run);
```

A real run also holds `partman_data_<id>` and, like a dry run, raises `partman: partition_data_proc or
undo_partition_proc has not finished on this table` while one of them is unfinished on the table.

Apply retention once, now, with the given values, without storing them in
`part_config`. A NULL argument means the configured value; with no retention
configured and none given it raises `partman: no retention: ...`. The retention rules
are the ones maintenance uses (see Retention): time tables expire by upper bound at or
below `NOW() - retention`, id tables by the maximum of the control column minus
`p_retention`; the last partition before `pmax` is never removed; `p_keep_table` 1
exchanges into archive tables in `p_retention_schema` (default: the table's schema),
0 drops. A schema that does not exist raises `partman: schema does not exist: <name>`,
and calling the id procedure on a time table (or the reverse) raises
`partman: table is partitioned by time, use drop_partition_time`. A `p_keep_table`
other than 0, 1 or NULL raises `partman: p_keep_table must be 0, 1 or NULL`. A `p_dry_run`
other than 0, 1 or NULL raises `partman: dry_run must be 0, 1 or NULL`.

`p_dry_run` 1 returns the statements (`action, statement, message`) without running
them. A real run returns no result set; the rows are in `partman.partman_result`. Logged
as `retention`, with run_id NULL. A failure raises `partman: retention failed: <message>`, with the first error of this call.
The result holds only the statements of this call.

*Since 1.3.0.* An id table whose highest value is more than `max_partitions_per_run` partitions ahead is refused, also in a dry run
(`retention failed: MAX(<column>) is over max_partitions_per_run partitions ahead; check for bad rows`). A real run
refuses while a transaction older than `long_trx_threshold` seconds holds a metadata lock on the table
(`retention failed: session <n> holds a metadata lock on the table in a long transaction`). A real run also raises
when `ALGORITHM=INSTANT` columns block `EXCHANGE`. After a lock wait timeout the remaining partitions are left for
the next call.

### drop_partition

*Since 0.9.0.*

```sql
CALL partman.drop_partition(p_table, p_options);
```

The same work as `drop_partition_time` and `drop_partition_id`, for a time or an id table (read from
`part_config`), with a JSON object instead of positional arguments. The two positional procedures keep their
signatures. Every key is optional; NULL or absent means the configured value, as for the positional procedures.
The lock, the retention rules, the result set, the logging and the errors are the same as for them.

| key | default | meaning |
|---|---|---|
| `retention` | the `retention` column | string, as `p_retention` |
| `keep_table` | the `retention_keep_table` column | true: exchange into archive tables, false: drop |
| `retention_schema` | the `retention_schema` column, else the schema of the table | schema of the archive tables |
| `keep_index` | the `retention_keep_index` column | true: archive tables keep their secondary indexes, false: only the primary key stays, plus one index for an `AUTO_INCREMENT` column that does not lead it. The `p_keep_index` of pg_partman |
| `reference_timestamp` | the current time | time tables only: `'YYYY-MM-DD HH:MM:SS[.ffffff]'`, the time that partitions are measured against instead of now. A wall-clock value in the time zone of the table (UTC for integer epoch and UUID tables), read the way the current time is; fractions are dropped. Refused on an id table. The `p_reference_timestamp` of pg_partman |
| `dry_run` | false | true: return the statements (`action, statement, message`) without running them |

An unknown key raises `partman: unknown option <key>`; a value of the wrong kind raises
`partman: option <key> must be ...`. The last partition before `pmax` is never removed, whatever the reference time.

```sql
CALL partman.drop_partition('app.events', '{"keep_table": true, "keep_index": false}');
CALL partman.drop_partition('app.events', '{"reference_timestamp": "2026-12-31 00:00:00", "dry_run": true}');
```

### config_cleanup

*Since 0.4.0.*

```sql
CALL partman.config_cleanup(p_table);
```

Stops managing the table: removes its `part_config` row. The table, its partitions
and its data are left exactly as they are, and old `part_log` rows are kept. The call is
logged (`config_cleanup`) before the row goes. A table that is not managed raises
`partman: not managed: <table>`. The table can be adopted again with `create_partition`.

## Tables

### part_config

One row per managed table.

| column | type | default | since | meaning |
|---|---|---|---|---|
| `id` | INT UNSIGNED | auto | 0.1.0 | |
| `table_schema`, `table_name` | VARCHAR(64) | | 0.1.0 | unique together |
| `control_column` | VARCHAR(64) | | 0.1.0 | |
| `control_type` | VARCHAR(64) | | 0.1.0 | `DATA_TYPE` of the column at registration (`datetime`, `timestamp`, `bigint`) |
| `partition_type` | ENUM('time','id') | | 0.1.0 | |
| `partition_method` | VARCHAR(32) | `range_columns` | 0.5.0 | `range_columns`, `range_unix_timestamp`, `range_int_epoch`, `range_to_days`, `range_to_seconds`, `range_year`, `range_columns_uuid7`, `range_columns_uuid7_text`, `range_columns_uuid1`, `range_columns_text`, `range_columns_custom`, `list_columns` |
| `partition_interval` | VARCHAR(32) | | 0.1.0 | normalized: `'1 day'`, `'1000000'` |
| `epoch` | VARCHAR(16) | `none` | 0.5.0 | `none`, `seconds`, `milliseconds`, `microseconds`, `nanoseconds`; not `none` only with `range_int_epoch`. With `range_columns_text` it holds `text_<format>` (`text_datetime`, `text_date`, ...) |
| `offset_id` | BIGINT | 0 | 0.3.0 | |
| `date_trunc_interval` | VARCHAR(16) | NULL | 0.3.0 | |
| `has_pmax` | TINYINT(1) | 1 | 0.5.0 | 1: the last partition is `pmax VALUES LESS THAN (MAXVALUE)`; 0: no catch-all, grown with `ADD PARTITION` (option `"pmax": false`, always 0 for `list_columns`) |
| `time_zone` | VARCHAR(64) | NULL | 0.5.0 | `TIMESTAMP` tables: the session time zone the bounds were computed in; `DATE` and `DATETIME` tables: the option `time_zone` (1.1.0), NULL when not given; NULL for the other tables |
| `premake` | INT UNSIGNED | 4 | 0.1.0 | |
| `infinite_time_partitions` | TINYINT(1) | 1 | 0.3.0 | |
| `max_partitions_per_run` | INT UNSIGNED | 100 | 0.1.0 | |
| `pmax_repair_max_rows` | BIGINT UNSIGNED | 100000 | 0.3.0 | above this, rows in `pmax` are only alerted; a value above 2^63-2 (9223372036854775806) behaves as 2^63-2 |
| `retention` | VARCHAR(32) | NULL | 0.1.0 | |
| `retention_keep_table` | TINYINT(1) | 1 (0 before 0.3.0) | 0.1.0 | |
| `retention_keep_index` | TINYINT(1) | 1 | 0.3.0 | |
| `retention_schema` | VARCHAR(64) | NULL | 0.1.0 | |
| `automatic_maintenance` | TINYINT(1) | 1 | 0.1.0 | |
| `maintenance_order` | INT | NULL | 0.3.0 | |
| `maintenance_last_run` | DATETIME | NULL | 0.3.0 | NULL after a failed run (`last_run_at` before 0.3.0) |
| `analyze_new_partition` | TINYINT(1) | NULL | 0.3.0 | NULL = global setting |
| `lock_wait_timeout` | INT UNSIGNED | 5 | 0.1.0 | seconds |
| `lock_retries` | INT UNSIGNED | 3 | 0.1.0 | |
| `lock_retry_sleep` | INT UNSIGNED | 2 | 0.1.0 | seconds |
| `long_trx_threshold` | INT UNSIGNED | 60 | 0.3.0 | skip the table while a transaction this old (seconds) holds a metadata lock on it; 0 disables |
| `sub_partition_method`, `sub_partition_expr`, `sub_partitions` | VARCHAR(8), VARCHAR(255), INT UNSIGNED | NULL | 0.7.0 | subpartitioning; see [Subpartitions](#subpartitions) |
| `partition_data_directory` | VARCHAR(255) | NULL | 0.7.0 | `DATA DIRECTORY` of new partitions |
| `datetime_string` | VARCHAR(32) | NULL | 0.7.0 | `DATE_FORMAT` pattern for time partition names; NULL = default per interval |
| `time_encoder` | VARCHAR(140) | NULL | 0.9.0 | `schema.function`: instant to bound text (`range_columns_custom`); NULL = built-in |
| `time_decoder` | VARCHAR(140) | NULL | 0.9.0 | `schema.function`: bound text to instant (`range_columns_custom`); NULL = built-in |
| `undo_in_progress` | TINYINT(1) | 0 | 0.6.0 | |
| `partition_data_in_progress` | TINYINT(1) | 0 | 0.6.0 | |
| `partition_data_position` | JSON | NULL | 0.6.0 | `partition_data_proc`: source or staging table and last copied key, for resume |
| `created_at` | DATETIME | now | 0.1.0 | |
| `export_target` | VARCHAR(512) | NULL | 1.1.0 | cold tier: `s3-<region>://bucket/prefix` (Aurora MySQL) or `file:///dir/prefix`; NULL = no cold tier. See [Cold tier](#cold-tier) |
| `export_format` | VARCHAR(8) | `csv` | 1.1.0 | `csv` or `text` for the server-side export |
| `export_warm_retention` | VARCHAR(32) | NULL | 1.1.0 | `'<n> <unit>'` with n of 1 or more: how long an archive table stays after its export is verified; NULL = until you drop it |

Columns are meant to be edited with plain `UPDATE`. Changing `partition_interval`
applies to partitions created from then on. Do not change `control_column`,
`partition_type` or `partition_method`; unregister and register again.

### part_settings

*Since 0.2.0.* Global settings. The columns are `name` (`VARCHAR(64)`, primary key), `value` (`VARCHAR(255)`) and `description`
(`VARCHAR(255)`, NULL allowed, free text; the installer fills it for the keys below). Change a setting with a plain `UPDATE`.

| name | default | meaning |
|---|---|---|
| `maintenance_wait` | `0` | seconds between tables; a larger value counts as 3600 |
| `analyze` | `off` | `on` = analyze the partition that has just stopped being current (`ALTER TABLE ... ANALYZE PARTITION`) after maintenance creates partitions; `part_config.analyze_new_partition` and the `p_analyze` argument override it |
| `skip_read_only` | `on` | do nothing on read-only servers and on Group Replication members that are not PRIMARY |
| `log_retention_days` | `90` | purge horizon for `part_log`, at most 10000 rows per call; `0` keeps everything; whole number 0 to 36500, a larger value counts as 36500, anything else counts as 0 and logs an `alert` row |
| `default_premake` | `4` | used when `premake` is NULL; whole number, a value above 8000 counts as 8000, a negative or non-numeric value counts as 4; 0 is accepted: `create_parent` with premake NULL then keeps 0 ahead, while `create_partition` raises it to 1 (its minimum) |
| `test_hooks` | `off` | `on` makes `_load_check` honour the session variables `@partman_test_threads_running`, `@partman_test_history_length` and `@partman_test_applier_queue` in place of the server load; for the test suite only (0.9.0). With `off` the variables are ignored, so a session that only has `EXECUTE` cannot fake a low load to get past a throttle limit. Only an account that can write `part_settings` can turn it on; leave it `off` in production |
| `schema_lock_wait` | `60` | seconds `run_maintenance_schema` (and the per-schema events) waits for `partman.maintenance` while another run holds it, before it logs `skip`; `0` skips at once, a value that is not a whole number of seconds counts as `60`, and a value above `3600` (one hour) counts as `3600` (0.9.0). `run_maintenance` and `run_maintenance_table` never wait |
| `raise_on_error` | no row (off) | *Since 1.3.0.* `on`: a run of `run_maintenance` that is not a dry run raises `partman: maintenance run <id>: <n> table(s) failed` after all tables, so cron or a client sees the failure. Add it with `INSERT INTO partman.part_settings (name, value) VALUES ('raise_on_error', 'on')` |

### part_throttle

*Since 0.9.0.* The external throttle flag, see `throttle_set`. One row at most: `id` (`TINYINT UNSIGNED`, primary key, always 1, enforced by a `CHECK` where the server enforces them), `reason` (`VARCHAR(255)`), `set_at` and `expires_at` (`DATETIME`, UTC; `expires_at` NULL = until `throttle_clear`) and `set_by` (`VARCHAR(128)`, the account that called `throttle_set`). A row is on while `expires_at` is NULL or in the future; no row, or an expired row, is off.

### part_log

| column | meaning |
|---|---|
| `id`, `logged_at` | |
| `run_id` | groups the rows of one call (0.3.0) |
| `config_id`, `table_schema`, `table_name` | NULL for run-level rows |
| `action` | `create_parent`, `create_partition`, `premake`, `retention`, `check_pmax`, `maintenance`, `analyze`, `gap_fill`, `config_cleanup`, `partition_data`, `undo`, `export`, `export_drop` (1.1.0), `convert_verify`, `convert_cutover` (1.1.0) |
| `status` | `ok`, `dry_run`, `retry`, `error`, `alert`, `skip`, `skipped` |
| `statement` | SQL run or planned |
| `message` | error text, counts, reason |

### part_export

*Since 1.1.0.* The manifest of the [cold tier](#cold-tier): one row per exported partition and format (unique key `parent_schema, parent_table, partition_name, format`). Rows are kept until you delete them.

| column | meaning |
|---|---|
| `id` | `BIGINT UNSIGNED`, auto increment |
| `parent_schema`, `parent_table` | the managed table |
| `partition_name` | the partition that was exported |
| `archive_schema`, `archive_table` | the archive table that was read; NULL when the export read the live partition |
| `target_uri` | object prefix or file path written |
| `format` | `csv`, `text`, or the format a client script reported (`parquet`) |
| `rows_table` | `COUNT(*)` of the source before the export |
| `rows_exported` | rows the export reported (`ROW_COUNT()` or the script) |
| `status` | `exported` (started, not yet checked), `verified` (the two counts are equal), `failed` |
| `error` | the server error or the difference, when failed |
| `started_at`, `finished_at` | |

Index `ix_status` is on `(parent_schema, parent_table, status, finished_at)`.

### part_async_queue

*Since 0.9.0.* The jobs of [partition_data_async](#partition_data_async). Rows are kept until you delete them; delete
finished jobs with a plain `DELETE`. A pending or running job is set `cancelled` (message `table no longer managed`)
when its table leaves `part_config` through `config_cleanup`, `undo_partition` or `undo_partition_proc`.

| column | meaning |
|---|---|
| `id` | job id (`BIGINT UNSIGNED`, auto increment), as returned by `partition_data_async` |
| `table_schema`, `table_name` | the managed table, as in `part_config` |
| `options` | the options passed to `partition_data_proc` (`JSON`, NULL = defaults; `LONGTEXT` with a check on MariaDB) |
| `status` | `pending`, `running`, `done`, `failed`, `cancelled` |
| `requested_at` | when the job was queued |
| `started_at`, `finished_at` | first start of the worker on the job; end of the job (`done`, `failed` or `cancelled`), NULL while it is not over |
| `runs` | how many times the worker started the job (more than 1 when runs stopped early or a worker died) |
| `resumes` | how many times a worker took the job over from a worker that stopped during the run; at 3 the next take-over sets the job `failed` |
| `message` | the last outcome: the error text of a failed job, `pmax is empty` when done |

The index `ix_status` is on `(status, id)`.

## Views

*Since 0.4.0.*

### partitions

Every partition of every managed table: `table_schema, table_name, position,
partition_name, lower_bound, upper_bound, table_rows, data_bytes, index_bytes,
is_pmax`. Bounds are text, never quoted. The format depends on the table:

| table | `lower_bound`, `upper_bound` |
|---|---|
| `range_columns`, `DATETIME` column | `'YYYY-MM-DD hh:mm:ss'` as MySQL stores it |
| `range_columns`, `DATE` column | `'YYYY-MM-DD'` |
| `range_to_days`, `range_to_seconds`, `range_year` | `'YYYY-MM-DD hh:mm:ss'`, built with `DATE_FORMAT` from the integer bound (a `DATE` column also shows `00:00:00`) |
| `range_unix_timestamp` (`TIMESTAMP`) | `'YYYY-MM-DD hh:mm:ss'` in the zone of the table (`part_config.time_zone`), converted from the session zone with `CONVERT_TZ`; a named zone needs the time zone tables |
| `range_columns_text` | `'YYYY-MM-DD hh:mm:ss'`, the text bound parsed with its format (session zone), not the string that is stored |
| `range_int_epoch`, `range_columns_uuid7`, `range_columns_uuid1`, `range_columns_uuid7_text` | `'YYYY-MM-DD hh:mm:ss'` in UTC, not the integer or the `BINARY` value that is stored |
| id (`range_columns` on an integer) | the integer |
| `list_columns` | `lower_bound` is the id and `upper_bound` is the id + 1 |

`lower_bound` is the upper bound of the previous partition, so it is NULL for the first partition (not for a
LIST table). `upper_bound` is NULL for `pmax`. The view is `show_partitions` for all
tables at once, without `is_current`: a view cannot read the data to find the current
partition. Row and byte figures are `information_schema` estimates.

**Caller privileges.** The view reads `information_schema.PARTITIONS` as the caller, and MySQL shows the
partitions of a table only to an account that holds a privilege on it. A caller without one sees no rows for
that table, with no error. The same holds for `status`. The `show_*` procedures run as the definer and have no
such limit. Grant `SELECT` on the managed tables, or read the views as an account that has it.

### status

One row per managed table, made for monitoring and exporters:

| column | meaning |
|---|---|
| `table_schema`, `table_name` | |
| `partitions` | count, `pmax` included |
| `premade` | partitions after the current one, `pmax` not counted (NULL for a custom encoder). Time: partitions whose lower bound is after now, in the `time_zone` of `part_config` (UTC for epoch tables). Id: partitions after the last one that holds rows (estimates); with rows in `pmax` it is 0 |
| `premake` | configured value |
| `pmax_rows_estimate` | from table statistics; use `check_default` for an exact answer. The view reads the statistics of `pmax` only, so reading it does not cost one table open per partition |
| `oldest_partition` | the first partition |
| `newest_partition` | the last partition before `pmax` |
| `maintenance_last_run` | |
| `seconds_since_last_run` | |
| `last_status` | worst status logged for the table in its latest maintenance run, ranked `ok`, `dry_run`, `skip`, `skipped`, `retry`, `alert`, `error`; NULL when nothing was logged |
| `errors_24h`, `alerts_24h` | `part_log` rows with that status in the last 24 hours, manual calls included |
| `partitions_left` | distance to the 8192 limit |
| `event_scheduler` | *since 1.1.0*, last column. `@@GLOBAL.event_scheduler` of the server: `ON`, `OFF` or `DISABLED`. The maintenance event needs `ON`; on RDS and Aurora it is `OFF` by default, so run `run_maintenance` from outside |

Nothing is scanned; the figures are estimates or counts of the moment you read.

Like `partitions`, the view reads `information_schema.PARTITIONS` as the caller. A caller with no privilege on a
managed table still gets its row, but with `partitions` 0, `premade` 0 and no `oldest_partition`,
`newest_partition` or `pmax_rows_estimate`, because the partitions are invisible to that caller. The other
columns come from `part_config` and `part_log` and are unaffected.

## Scripts

*Since 0.6.0.*

### bin/create_definer.sql

Creates the account that owns the routines, with the privileges mysql_partman needs and nothing more.
The name, host and password are three `SET` lines at the top of the file.

```bash
mysql -u root -p < bin/create_definer.sql          # after editing the SET lines
./build.sh --definer 'partman_owner@localhost'
mysql -u partman_owner -p < dist/mysql_partman--<version>.sql
```

The owner holds no `SUPER`, `FILE`, `RELOAD`, `CREATE USER` or `GRANT OPTION`:

| scope | privileges | what for |
|---|---|---|
| `partman.*` | `SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, CREATE ROUTINE, ALTER ROUTINE, EXECUTE, EVENT, CREATE VIEW, CREATE TEMPORARY TABLES` | its own tables, routines, views, event and the temporary tables `_partition_bounds` (`_bounds`) and `_partition_decoded` (`_decode_bounds`, which retention and maintenance also call); it creates schema `partman` itself |
| `*.*` | `SELECT, INSERT, DELETE, ALTER, CREATE, DROP, INDEX, TRIGGER` | the managed schemas and the retention schemas: `REORGANIZE`, `ADD`, `DROP PARTITION`, `EXCHANGE PARTITION`, `ANALYZE`, `CREATE TABLE ... LIKE`; `SELECT` is also what makes `information_schema` show a table's partitions to the account |
| `*.*` | `PROCESS` | the long-transaction pre-check (`INNODB_TRX` shows only the account's own transactions without it) |
| `performance_schema.metadata_locks`, `performance_schema.threads` | `SELECT` | the same pre-check. Without `PROCESS` and these two, the pre-check is silent and every table is maintained |

For per-schema grants instead of `*.*`, the file ends with a commented variant: the same eight
privileges on each managed schema and each retention schema. The retention schema must exist and
the owner must hold a privilege on it, or `create_partition` answers `schema does not exist`; a
managed table in a schema without a grant is refused as not found.

`TRIGGER` lets the owner see the triggers of a table, which `partition_data_proc` with `method` `stage` checks.
It also lets the account create and drop triggers. An owner that already exists needs `bin/create_definer.sql` run
again. With per-schema grants, add `TRIGGER` to each grant. The script stops before `CREATE USER` when the password is
empty or still `CHANGE_ME`.

`EXECUTE ON partman.*` is administrator access: the routines run with the rights of the owner. `EXECUTE` on
`partition_data_proc` or `undo_partition_proc` alone lets a caller read and delete everything the owner reaches. Do
not grant it to application accounts. The views `status` and `partitions` also need `SELECT` on
the view, and, because `information_schema` inside a view is filtered by the caller's privileges
and not the definer's, they list partitions only for tables the caller can read; the `show_*`
procedures have no such limit.

Prerequisite: while the binary log is on, MySQL lets only an account with `SUPER` create a stored
function unless the server has `log_bin_trust_function_creators = 1` (the RDS and Aurora default).
Set it once as an administrator before installing as the owner; the install otherwise stops with
error 1419 naming the variable. A missing privilege later shows up in `part_log` as an `error`
row with the server message (`ALTER command denied to user ...`, errno 1142) and
`maintenance_last_run` NULL.

`tests/shell/test-least-privilege.sh` installs as this account and runs the workload as a user with
only `EXECUTE`.

### bin/dump_partition.sh

Dumps one archive table (the standalone tables that `retention_keep_table` leaves behind), verifies
the dump, and drops the table only when asked and only after the verification passed.

```bash
bin/dump_partition.sh [options] SCHEMA.TABLE
bin/dump_partition.sh [options] --verify DUMPFILE
```

| option | meaning |
|---|---|
| `--defaults-file FILE`, `--host`, `--port`, `--user` | connection. The password comes from the option file (mode 600) or `MYSQL_PWD`; a password on the command line is refused |
| `--output-dir DIR` | default the current directory, created if missing |
| `--compress gzip\|zstd\|none` | default `gzip` |
| `--drop` | drop the table after the dump verified |
| `--verify DUMPFILE` | verify an existing dump (and, with `--drop`, drop its table), for dumps moved to other storage first |
| `--dry-run` | run the read-only checks, print the plan, write and drop nothing |

Steps: refuse a table that still has partition definitions (a partitioned table, or a partition still
attached to one), is not a base table, or is in `partman.part_config`; count the rows; `mysqldump
--single-transaction --skip-extended-insert` (one `INSERT` per row); write `<dump>.sha256` (SHA-256,
`sha256sum` format) and `<dump>.meta` (table, row count, server version, time); verify: the checksum
is re-read, the dump must decompress, end with the mysqldump completion line and hold as many
`INSERT` lines as the recorded row count, and the table must hold that many rows now; with `--drop`,
the row count is checked again right before `DROP TABLE`. Any failed check keeps the table and the
files and exits 1 (2 for a usage error). The account needs `SELECT` and `LOCK TABLES` on the table,
and `DROP` with `--drop`. Counterpart of `dump_partition.py`.

### bin/throttle_on_replica_lag.sh

An example watcher for cron: it reads the lag of the async replicas and sets or clears the external throttle flag on the source.

```bash
bin/throttle_on_replica_lag.sh [options] --max-lag SECONDS REPLICA_HOST...
```

| option | meaning |
|---|---|
| `--max-lag SECONDS` | lag above which the flag is set (required) |
| `--expiry SECONDS` | how long the flag lasts when set, default 120; use at least twice the cron interval |
| `--host`, `--port`, `--user`, `--defaults-file FILE`, `--defaults-extra-file FILE` | connection, used for the source and for every replica. The password comes from an option file (mode 600), for example `--defaults-extra-file=/etc/partman/throttle.cnf`, never from the command line or the crontab |
| `--query-timeout SECONDS` | limit for each client call, default 20, 1 to 3600. Needs `timeout` or `gtimeout`; without them only the connect timeout applies |
| `--dry-run` | print what would be done, change nothing |

`--max-lag`, `--expiry`, `--query-timeout`, `--host`, `--port` and `--user` also accept the form `--option=value`.

For each replica it runs `SHOW ALL SLAVES STATUS` (MariaDB, so named channels are read), else `SHOW REPLICA STATUS` (`Seconds_Behind_Source`), else `SHOW SLAVE STATUS` (`Seconds_Behind_Master`). With several replication channels on one replica the largest lag counts, and a channel with a stopped SQL thread or a NULL lag counts as lagging; a lag that is not a whole number is treated as unknown. When the worst lag is over `--max-lag`, or a replica's SQL thread is stopped, its lag is NULL or unknown, it is not a replica or it cannot be read (the client's error goes to stderr), it sets the flag on the source with a reason such as `throttle_on_replica_lag: replica <host> lag <n> s > <max>`, `throttle_on_replica_lag: replica <host> cannot be read` or `throttle_on_replica_lag: replica <host> SQL thread is not running`, and the expiry; otherwise it clears the flag.

Ownership: the watcher owns only a flag whose reason starts with the tag `throttle_on_replica_lag: ` (every reason it writes does). It clears the flag only when the current reason starts with that tag, and it sets the flag only when there is no row, the row is its own or the row has expired, each in one SQL statement, so a flag set by hand with `throttle_set` (a reason not starting with the tag) is never cleared or overwritten by the script; do not start a manual reason with the tag. Because it writes `part_throttle` directly to do that, the account needs `SELECT`, `INSERT`, `UPDATE` and `DELETE` on `partman.part_throttle` on the source (not only `EXECUTE`), and `REPLICATION CLIENT` (MySQL) or `REPLICA MONITOR` (MariaDB) on the replicas.
