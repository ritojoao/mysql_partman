# Design: time encoder and decoder by name

Status: not implemented (steps 1 to 3 are in, with no behaviour change). This page records why, and the steps to get there.

pg_partman partitions a text or uuid control column by time when you name two functions: an encoder
(timestamp to control value, used to write partition bounds) and a decoder (control value to timestamp, used to
read bounds and rows). mysql_partman has a fixed set instead: `text_format` (5 formats on `CHAR`/`VARCHAR`),
`epoch` and `uuid` (`v1`, `v7`). See [parity.md](parity.md).

## Feasibility

A stored procedure can call a user function by name through dynamic SQL:

```sql
SET @q = CONCAT('SELECT ', fn, '(?) INTO @v');
PREPARE s FROM @q; SET @t = ...; EXECUTE s USING @t; DEALLOCATE PREPARE s;
```

A stored function or a view cannot run `PREPARE`. So the idea works only at conversion sites that are inside
procedures, or that can be rewritten to convert once in a procedure and pass the result on. Here that is not a
small change: the conversion is done by plain functions that are called from set-based SQL, from two views and
from `GROUP_CONCAT` queries over `information_schema.PARTITIONS`. A call to a user function cannot be placed
inside those queries, so the sites below must be restructured first. That is a rewrite of the bound handling,
not an added option. No SQL was changed.

## Call graph of the conversion sites

Both directions go through three functions, all in `sql/functions/`, all `NO SQL` and called per row:

- `_time_to_bound(t, method, epoch, ctype)`: instant to bound text (DDL). Case `range_columns_text` is the
  `text_format` path (`QUOTE(DATE_FORMAT(t, _text_format(epoch)))`).
- `_bound_to_time(desc, method, epoch, tz)`: `PARTITION_DESCRIPTION` to instant. Case `range_columns_text` uses
  `STR_TO_DATE(..., _text_format(epoch))`.
- `_value_to_time(val, method, epoch)`: a row value (`MIN`/`MAX` of the column) to instant.

`_text_format` and `_time_literal` are the helpers below them.

### Encode: `_time_to_bound` (instant to text), called from procedures

| File | What it does | Inside |
|------|--------------|--------|
| `procedures/_create_partition.sql` (544, 546, 627) | initial partitions, and the check that existing bounds match the layout | procedure |
| `procedures/_create_until.sql` (126, 128) | create partitions up to an instant | procedure |
| `procedures/_maintain_core.sql` (189, 191) | premake in maintenance | procedure |
| `procedures/partition_gap_fill.sql` (97, 134, 137) | gap fill | procedure |
| `procedures/show_partition_name.sql` (91) | which partition holds an instant | procedure |

All of these are reachable from a procedure: each can call a procedure `_encode_time(id, t, OUT txt)` that
does the dynamic call.

### Decode: `_value_to_time` (row value to instant), called from procedures

| File | Site | Inside |
|------|------|--------|
| `procedures/_create_partition.sql` (512, 513) | MIN and MAX of the column for adoption | procedure |
| `procedures/_maintain_core.sql` (163, 176) | newest row decides how far to premake | procedure |
| `procedures/partition_data_proc.sql` (461, 557, 617) | create partitions up to the max value before moving rows | procedure |

Also reachable: the argument is a user variable already read by a procedure.

### Decode: `_bound_to_time` (bound text to instant), the hard part

| File | Site | Inside |
|------|------|--------|
| `procedures/_bounds.sql` (91) | `INSERT ... SELECT` with `_bound_to_time` per partition, feeds `show_partitions`, `_retention_apply` users and others | set-based query in a procedure |
| `procedures/_retention_apply.sql` (66) | `GROUP_CONCAT` of partitions whose bound is `<= v_t_cut` | set-based query in a procedure |
| `procedures/_maintain_core.sql` (152, 259) | last bound, and partitions after a reference instant | scalar and set-based |
| `views/partitions.sql` (21) | `DATE_FORMAT(_bound_to_time(...))` per row, all managed tables | view |
| `views/status.sql` (41) | count of future partitions, all managed tables | view |

Also in `_create_partition.sql` (779) there is an inline `STR_TO_DATE(..., _text_format(...))` that checks
existing bounds on adoption; it is a separate copy of the decode and needs the same treatment.

The set-based sites cannot call a user function by name. They can only work if the instants are materialized
first, in a procedure, into a table (the `_partition_bounds` temporary table is the natural place), and the
`WHERE` clauses then read that table instead of `information_schema`.

The two views are the real blocker. A view runs in the caller's session with no way to `PREPARE`. For custom
tables the views would have to either show the raw bound (no decoding), or read decoded bounds from a stored
table kept up to date by maintenance and DDL, which can go stale.

## Refactor, in order

Each step can ship alone and keeps every existing test passing.

1. **Single decode procedure.** Add `_decode_bounds(id)` that fills a per-session table with `(pos, name, desc,
   upper_t)` for every partition, using `_bound_to_time` for the built-in methods. Move `_bounds.sql` onto it.
   No behaviour change. Done: the table is `_partition_decoded` (`pos`, `name`, `bound_desc`, `upper_t`); `_bounds` reads it for
   the bounds and adds the statistics from `information_schema`.
2. **Retention and maintenance from the table.** Replace the `information_schema` queries in
   `_retention_apply.sql` (66) and `_maintain_core.sql` (152, 259) by queries on that table. No behaviour change. Done, with the id branches left as they were
   (they do not call `_bound_to_time`).
3. **Encode procedure.** Add `_encode_time(id, t, OUT txt)` wrapping `_time_to_bound` and switch the five
   encode files above to it. Also the inline copy at `_create_partition.sql` (779), replaced by a call to the
   decode procedure. Value decode: `_decode_value(id, val, OUT t)` for the three files in the second table.
   Done in part, with no behaviour change: `_encode_time` and `_decode_value` wrap `_time_to_bound` and
   `_value_to_time` for the method, epoch and control type in `part_config`, and refuse an unknown id like
   `_decode_bounds`. Converted: `_create_until.sql` (126, 128), `_maintain_core.sql` (165, 178, 191, 193),
   `partition_gap_fill.sql` (97, 134, 137), `show_partition_name.sql` (91), `partition_data_proc.sql` (461, 557,
   617) and the uuid check in `_create_partition.sql` (627). Left for step 6 (dynamic SQL): `_create_partition.sql`
   (512, 513, 544, 546), which run before the `part_config` row exists, so the id based procedures cannot read
   the method (they need the row, or a variant that takes the method, once step 6 reads the function names from
   the options); and the inline `STR_TO_DATE` check at `_create_partition.sql` (779), which runs per row of
   `information_schema.PARTITIONS` inside one `SELECT`, so it cannot become a `CALL`.
4. **Views.** Decide the view story (raw bounds for custom tables, or a stored cache). Either change the
   `partitions` and `status` output for custom tables and document it, or add a cache table. The cache is a
   layout change and goes in `sql/updates/` for the release it ships in.
5. **Option and layout.** New nullable columns `time_encoder` and `time_decoder` in `part_config`, a new
   partition method `range_columns_custom`, options `time_encoder` and `time_decoder` on `create_partition`,
   `dump_partitioned_table_definition` output, install and update scripts.
6. **Custom branch.** In the procedures of steps 1 and 3, the `custom` method calls the function through
   dynamic SQL. Documented refusals in the first version: subpartition adoption, `partition_data_proc` with
   method `stage`, anything else that stays inside a stored function.

## Validation rules (step 5)

- `time_encoder` and `time_decoder` are both required, each a `schema.function` name; refused together with
  `text_format`, `epoch` or `uuid`.
- Each name matches a strict identifier pattern (letters, digits, `_`, `$`, one dot, at most 64 characters per
  part), and is stored and used quoted with `_qi`; anything else is refused.
- Each exists in `information_schema.ROUTINES` as a `FUNCTION` and has exactly one parameter
  (`information_schema.PARAMETERS`).
- Round trip on one sample instant: `decoder(encoder(t)) = t`, else refused.
- Monotonic on two instants: `encoder(t1) < encoder(t2)` in the collation of the column, else refused
  (`RANGE COLUMNS` needs order-preserving text).

## Test plan

New `tests/test-time-encoder-decoder.sql`, modelled on `test-text-time-daily.sql`, with its own encoder and
decoder functions in the test schema (a `VARCHAR(20)` column holding `D` plus `YYYYMMDDHHMMSS`):

- create, bounds text, premake through maintenance with the test time hook, retention drop, `show_partition_name`,
  rows in the right partitions, `check_default`, gap fill, dump round trip;
- every validation error: missing function, two-parameter function, bad name, only one of the two, combined with
  `text_format`, non-monotonic encoder, decoder that does not invert;
- every documented refusal;
- `tests/test-install.sql` routine count and column count of `part_config`, `tests/test-api-surface.sql`.

Steps 1 to 4 need the existing text, epoch and uuid tests to stay green, as they cover the refactor.

## Effort

Rough, for one person who knows the code: step 1 and 2 one to two days each, step 3 one day, step 4 one to two
days (more with a cache), steps 5 and 6 two days, tests and docs two days. About eight to ten working days, mostly
in steps 1 to 4, which change code that works today for every table.

## Doubts to settle before starting

- MariaDB `PREPARE` and `EXECUTE ... USING` of a `SELECT fn(?) INTO @v` are expected to behave as on MySQL, but
  this was not run on either engine.
- The monotonic and round trip checks depend on the collation of the column: a case-insensitive or accent
  insensitive collation can make two different encoded values compare equal.
- A user function that reads tables or is not deterministic makes bound text unstable; the checks above only
  sample two or three instants.
