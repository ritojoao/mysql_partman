# MariaDB 11.4: compatibility survey and porting plan

## Status

Not supported yet. The harness can run MariaDB images (`MPM_IMAGES=mariadb:11.4 tests/run.sh`); SQL fixes are tracked
in the list below. MariaDB test failures are expected until they are fixed. The install-time fixes below are marked `fixed (unverified)`:
no MariaDB server was available to confirm them.

**Survey state (read this first).** The runner can target `mariadb:11.4` (see "Runner" below), but **no install error
and no test result below was measured yet.** Sections marked *predicted* come from reading `sql/` against MariaDB 11.4
documentation and known behaviour; they must be confirmed by running the install and the suite. The sections
"Install errors" and "Test files" are placeholders to be filled in from a real run (procedure at the end).

## Runner

`tests/run.sh` picks the client and the root password variable by image name:

- an image whose name starts with `mariadb` runs `mariadb` as the client (`MPM_CLIENT=mariadb`); everything else keeps `mysql`;
- MariaDB images get `-e MARIADB_ROOT_PASSWORD` and `--event-scheduler=ON` (the MariaDB image defaults to OFF); MySQL
  images get `-e MYSQL_ROOT_PASSWORD` and the same `docker run` line as before;
- the per-image header prints the flavor (`[mariadb]` or `[mysql]`);
- `tests/lib.sh` uses `${MPM_CLIENT:-mysql}` in both the `docker exec` and the `-h HOST` paths;
- `tests/run-local.sh` falls back to `mariadb` when `mysql` is not in `PATH`, and honours `MPM_CLIENT`;
- `tests/shell/test-least-privilege.sh`, `test-view-privileges.sh` and `test-dump-partition.sh` use `MPM_CLIENT` too.
  `bin/dump_partition.sh` also needs `mysqldump`; the MariaDB 11.x images name it `mariadb-dump` (set `MYSQLDUMP`),
  which the test does not do yet.

```
MPM_TAG=maria MPM_IMAGES="mariadb:11.4" bash tests/run.sh
```

## Incompatibilities (predicted, confirm with a run)

Effort: small = a line or two, medium = one routine rewritten, large = new design or a feature without a MariaDB equivalent.

| # | object | what breaks | errno | proposed fix | effort | status |
|---|---|---|---|---|---|---|
| 1 | `_bounds`, `check_unique`, others: `information_schema_stats_expiry` | `@@SESSION.information_schema_stats_expiry` and `SET SESSION information_schema_stats_expiry` do not exist (MySQL 8 only). `DECLARE v_old_exp ... DEFAULT @@SESSION...` fails at runtime, `SET SESSION` fails | 1193 | read and set it only when `_server_flavor() = 'mysql'`; MariaDB statistics are not cached; done: `_bounds` reads, sets to 0 and restores it with PREPARE, only on MySQL | small | Status: done (0.7.0) |
| 2 | `dump_partitioned_table_definition`, `_batch_range`: `CAST('{}' AS JSON)`, `CAST('true' AS JSON)`, `CAST(@partman_k AS JSON)` | MariaDB has no `CAST(... AS JSON)` (JSON is a `LONGTEXT` alias with `JSON_VALID` check) | 1064 | done: `JSON_MERGE_PATCH('{}', ...)` and `JSON_EXTRACT('<literal>', '$')`; `_batch_range` uses `JSON_EXTRACT(@partman_k, '$')` (the value is the text of a `JSON_ARRAY` of strings built by `_pk_columns`, so it is valid JSON) | small | Status: done (0.7.0) |
| 3 | `JSON_OBJECT(k, TRUE/FALSE)` in `create_parent`, `partition_data_proc`, `dump_partitioned_table_definition` | MariaDB returns `1`/`0` where MySQL returns `true`/`false`; options round trip and tests that compare JSON text differ | none (wrong result) | use `JSON_OBJECT(k, JSON_EXTRACT('true','$'))` or a string literal `'true'` per flavor; compare with `JSON_VALUE` | small | Status: reviewed, no change needed (0.7.0). Sites: `create_parent` (`JSON_OBJECT('premake', n)`, no boolean: safe); `partition_data_proc` lines with `partition_data_position` (strings, integers and a key: no boolean: safe); `dump_partitioned_table_definition` (`pmax` and `list` now come from `JSON_EXTRACT('false'/'true','$')`, the other options are 1/0 column values: open until measured on 11.4, since `JSON_EXTRACT` of a literal may give text `false`/`true` or `1`/`0` there) |
| 4 | `part_config.partition_data_position JSON` and every `IN p_options JSON` parameter | accepted as `LONGTEXT` alias; no validation of the parameter type in routines, `JSON_TYPE(NULL)`, `JSON_TYPE('"x"')` results differ in corner cases (the option validators `_option_int`, `_option_bool`, `_option_keys` rely on MySQL's `JSON_TYPE` names such as `INTEGER`, `BOOLEAN`, `OBJECT`) | none (wrong result) | test the type names on 11.4 (`JSON_TYPE` returns `INTEGER`, `BOOLEAN`, `STRING`, `OBJECT`); add a flavor branch where they differ | medium | Status: open (needs a MariaDB run to find where the type names differ; not guessed) |
| 5 | `JSON_KEYS`, `JSON_LENGTH`, `JSON_CONTAINS`, `JSON_EXTRACT` paths `$[i]`, `JSON_UNQUOTE` | present in 11.4 (`JSON_KEYS` from 10.9); path quoting and `JSON_CONTAINS` on scalars follow MariaDB rules | none expected | no change expected, covered by the options tests | small | Status: reviewed (unverified): no change |
| 6 | `_run_maintenance`: `@@GLOBAL.super_read_only` | variable does not exist in MariaDB | 1193 | MariaDB has `read_only` only (SUPER or READ ONLY ADMIN users bypass it); branch on flavor and read `@@GLOBAL.read_only`; done: `super_read_only` and `innodb_read_only` are read with PREPARE on MySQL, 0 on MariaDB | small | Status: fixed (unverified): `super_read_only` and `innodb_read_only` read with PREPARE on MySQL, 0 on MariaDB |
| 7 | `_maintain_core`: long-transaction check over `performance_schema.metadata_locks` + `threads` + `information_schema.INNODB_TRX` | tables exist in 11.4, but the `mdl` instrument is off by default and `performance_schema` must be on; the code already swallows errors (`CONTINUE HANDLER`) so the check would silently do nothing. `INNODB_TRX.trx_started`, `trx_mysql_thread_id` exist | none (silent) | keep the join, add to the docs that `performance_schema=ON` and `UPDATE performance_schema.setup_instruments SET ENABLED='YES' WHERE NAME='wait/lock/metadata/sql/mdl'` are required; alternative: `information_schema.INNODB_TRX` alone plus `SHOW OPEN TABLES`-style heuristics is not exact | medium | Status: reviewed (unverified): no code change; the handler keeps the check silent when the `mdl` instrument is off; `performance_schema=ON` and the `wait/lock/metadata/sql/mdl` instrument must be enabled for it to work |
| 8 | `_retention_apply`: `information_schema.INNODB_TABLES.TOTAL_ROW_VERSIONS` | column absent in MariaDB; the code already checks for the column and skips detection. MariaDB instant ADD/DROP COLUMN (10.3/10.4+) and `EXCHANGE PARTITION`: MariaDB 10.6+ allows exchange when both tables have the same instant-column history or it rebuilds; behaviour to be measured | 1736/1731 or none | keep the skip; add a test that does ADD COLUMN INSTANT, then retention, on MariaDB, and map the error to the existing alert | medium | Status: reviewed (unverified): no code change; the `TOTAL_ROW_VERSIONS` column check already skips detection on MariaDB; the MariaDB instant-column test is still to be written |
| 9 | `_retention_apply`: `EXCHANGE PARTITION` into an archive table | MariaDB supports it, plus `WITHOUT VALIDATION`; MySQL's `WITH VALIDATION` / `WITHOUT VALIDATION` keywords are accepted by MySQL as well, MariaDB rejects `WITH VALIDATION` | 1064 if emitted | do not emit either keyword by default; on MariaDB optionally emit `WITHOUT VALIDATION` after a bound check (opt-in `exchange_validation` setting) | small | Status: fixed (unverified): neither `WITH VALIDATION` nor `WITHOUT VALIDATION` is emitted; the optional `exchange_validation` setting is not implemented |
| 10 | `PARTITIONS.PARTITION_DESCRIPTION` for `RANGE COLUMNS(datetime)` | MariaDB stores the literal with quotes like MySQL (`'2026-11-10 00:00:00'`); for `DATE` and integers the same; `MAXVALUE` as text. Expected compatible, to confirm for `LIST COLUMNS` and `BINARY(16)` | none expected | confirm in `test-show-partitions`; keep the `_bound_to_time` ELSE branch | small | Status: reviewed (unverified): no change |
| 11 | uuid7: `BINARY(16)` bounds, `_bound_to_time`, `_create_partition` readback with `REGEXP` on `PARTITION_DESCRIPTION` | MariaDB renders binary partition values differently from MySQL (and `UUID` native type from 10.7 is a distinct column type, `control_type = 'uuid'`); `RANGE COLUMNS` on `BINARY(16)` may be refused or rendered as hex text | 1064 / readback mismatch | the code already refuses with "uuid7 control columns are not supported on this server version" when bounds do not round trip: keep `range_columns_uuid7` experimental and MySQL-only on the first MariaDB release; native `UUID` support is a later step | large | Status: open |
| 12 | `REGEXP` / `REGEXP_REPLACE` (`_parse_interval`, `show_partition_name`, `_create_partition`, `_bound_to_time`) | MariaDB uses PCRE (10.0.5+): `\d`, `\b` work, `[[:<:]]` differs; `REGEXP_REPLACE` exists. Patterns in the code use plain classes and anchors | none expected | confirm; no change expected | small | Status: reviewed (unverified): no change |
| 13 | `SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT`, `RESIGNAL`, `GET DIAGNOSTICS CONDITION 1 ... MYSQL_ERRNO, MESSAGE_TEXT` | supported (MariaDB 10.0+). Lock wait errno 1205 and deadlock 1213 are the same | none | none | small | Status: reviewed (unverified): no change |
| 14 | `ALTER TABLE ... REORGANIZE PARTITION` (pmax split, `partition_gap_fill`) | supported; with `ALGORITHM=INPLACE`/`COPY` only (no `INSTANT` for partition DDL in MariaDB). No explicit `ALGORITHM=` or `LOCK=` is emitted by the code, so no break; behaviour for an empty pmax is a metadata-only change in 11.4 InnoDB (to be measured, same assumption as `scope.md`) | none expected | measure with a populated pmax; document cost | medium | Status: reviewed (unverified): no change; no `ALGORITHM=`/`LOCK=` is emitted |
| 15 | `ALTER TABLE ... DROP PARTITION`, `ADD PARTITION`, `REMOVE PARTITIONING` | supported. MariaDB adds `DROP PARTITION IF EXISTS` and `ADD PARTITION IF NOT EXISTS`, useful for idempotent repair | none | optional: use `IF [NOT] EXISTS` on MariaDB to make retries safe | small | Status: open |
| 16 | `CONVERT PARTITION ... TO TABLE` / `CONVERT TABLE ... TO PARTITION` (10.7+) | not used today; MariaDB alternative to `EXCHANGE PARTITION` for archiving without creating the empty twin | none | optional second path for `retention_keep_table` | medium | Status: open |
| 17 | `CREATE OR REPLACE VIEW ... AS` with `LAG() OVER (PARTITION BY ...)`; `DEFINER` rewrite in `build.sh` | MariaDB supports `CREATE OR REPLACE VIEW` and window functions (10.2+). `build.sh --definer` sed turns `CREATE OR REPLACE VIEW` into `CREATE OR REPLACE DEFINER=... SQL SECURITY DEFINER VIEW`, valid on MariaDB | none | none | small | Status: reviewed (unverified): no change |
| 18 | `CREATE DEFINER`, `bin/create_definer.sql`, least privilege | MariaDB privilege names differ: no `SYSTEM_VARIABLES_ADMIN`, `PERSIST_RO_VARIABLES_ADMIN`, `ROLE_ADMIN`; `SET GLOBAL` needs `SUPER` or `READ_ONLY ADMIN`, `CONNECTION ADMIN`, `BINLOG ADMIN` style grants; `PROCESS` is needed for `INNODB_TRX` | 1064 on `GRANT` | MariaDB-specific `bin/create_definer.sql` variant | medium | Status: open |
| 19 | Events: `CREATE EVENT ... ON SCHEDULE EVERY ... DO CALL`, `event_scheduler` | supported. In the MariaDB image the scheduler is OFF by default (same as MySQL 8 is ON); the harness now starts MariaDB with `--event-scheduler=ON`; `shell/test-event-scheduler.sh` also sets it itself | none | none for the event; document that it must be enabled | small | Status: reviewed (unverified): no change; document that the scheduler must be on |
| 20 | `part_settings`, `part_config`, `part_log` DDL: `DATETIME(3)`, `ENUM`, `DEFAULT CURRENT_TIMESTAMP(3)`, `COMMENT` with doubled quotes | all supported | none | none | small | Status: reviewed (unverified): no change |
| 21 | `SET SESSION lock_wait_timeout`, `@@SESSION.group_concat_max_len`, `@@SESSION.time_zone`, `GET_LOCK`, `SLEEP`, `PREPARE` | exist; MariaDB's `group_concat_max_len` default is 1M (MySQL 1024), harmless. `GET_LOCK` allows several locks per session in both | none | none | small | Status: reviewed (unverified): no change |
| 22 | Reserved words / identifiers: columns named `position`, `retention`, `offset_id`, `statement`, `message` | `position` is quoted in the view; MariaDB 11.4 adds few reserved words (none used unquoted as far as read), confirm at install | 1064 if any | quote | small | Status: reviewed (unverified): no change |
| 23 | System-versioned tables (`WITH SYSTEM VERSIONING`) | `PARTITION BY SYSTEM_TIME` partitions appear in `information_schema.PARTITIONS` with `PARTITION_METHOD = 'SYSTEM_TIME'` and `PARTITION_DESCRIPTION` of `CURRENT` or a timestamp; `create_parent` must refuse them and `_bounds`/`partitions` must skip them | none | check `PARTITION_METHOD`; refuse with a clear message (already in `scope.md` M8) | small | Status: fixed (unverified): `_create_partition` refuses `SYSTEM_TIME` partitioning with a clear message |
| 24 | MariaDB `AUTO` partitions (`PARTITION BY RANGE ... INTERVAL`, 11.2+) | MariaDB can create partitions on demand with `INTERVAL`; the manager's premake model is not needed there but retention is | none | document as an alternative; do not manage `AUTO` tables | small | Status: reviewed (unverified): not managed (refused by the generic layout check); not an install problem |
| 25 | `_run_maintenance`: Group Replication role query `SELECT MEMBER_ROLE FROM performance_schema.replication_group_members` | the table does not exist in MariaDB (Galera uses `wsrep_*` status variables instead); the query fails with errno 1146 unless it is guarded | 1146 | branch on flavor; on MariaDB treat the role as NULL, optionally skip when `wsrep_ready` is OFF or the node is not Primary | small | Status: fixed (unverified): the role query runs through PREPARE on MySQL only (`@@GLOBAL.server_uuid` fails at CREATE on MariaDB, errno 1193, measured by CI); the role stays NULL on MariaDB |

### Install errors (to be measured)

Only one install error is measured, and by CI, not by this work: on both MariaDB images the install stopped with
`ERROR 1193 (HY000) at line 2829: Unknown system variable 'server_uuid'` (`_run_maintenance`, row 25). That reference
now goes through dynamic SQL on MySQL only. A sweep of `sql/` for other static MySQL-only system variables, tables
and syntax found none left (`@@SESSION`/`@@GLOBAL` uses that remain are `time_zone`, `lock_wait_timeout`,
`group_concat_max_len` and `read_only`, which MariaDB has). Rows 1 to 3 and 6 were done in 0.7.0. Row 11 (uuid7) is large and
left as is. Rows 15 (`IF [NOT] EXISTS`) and 16 (`CONVERT PARTITION`) are optional extras and 18 (MariaDB privilege script) is a separate
medium feature; all three are left open. Whether the install is now clean on MariaDB is **not verified**; nothing was run.

The suite starts with `sql < dist/mysql_partman--0.8.0.sql`; the runner stops at the first error. To list every error,
run the install with `--force` on a scratch container and read the `ERROR` lines (procedure below). Predicted first
failures, in order of the install file: none in `part_config`, `part_log`, `part_settings` (plain DDL); the guards use
`SIGNAL` (works); the first runtime failures come from items 1, 2 and 6, which only fail when a routine runs, because a
stored routine that references an unknown system variable (`@@SESSION.information_schema_stats_expiry`) is rejected at
`CREATE` time in MariaDB with errno 1193. So expect the `CREATE PROCEDURE _bounds`, the procedures that read
`super_read_only`, and any that read `information_schema_stats_expiry` to fail at install. Measured count: **not yet measured.**

The first install error seen by the runner on 11.4.13 was in `CREATE PROCEDURE _batch_range(IN p_from TEXT, IN p_pk
TEXT, IN p_desc TEXT, IN p_arr TEXT, IN p_isnum VARCHAR(64), ...` (the message was cut off by the runner; the errno
and message line was not captured before the host stopped answering). `_batch_range` is a statement-builder procedure
that uses the `JSON` and `CAST` forms above, which makes item 2 or 4 the likely cause.

### Test files (to be measured)

74 SQL files (`tests/test-*.sql`) plus 10 shell tests. Because the install fails, every file is expected to
"cannot load" until the install errors are fixed. Predicted outcome after fixing items 1, 2, 3, 6: the time and id
families (`test-time-*`, `test-id-*`, `test-adopt-*`, `test-no-pmax`, `test-show-partitions`) should pass; the families
that depend on JSON round trips (`test-create-partition-options`, `test-dump-definition`,
`test-partition-data-*`, `test-create-parent-wrapper`) are the next risk; `test-uuid7` (if present) and
`shell/test-least-privilege.sh`, `test-dump-partition.sh`, `test-event-scheduler.sh`, `test-read-only.sh`,
`test-long-trx.sh` need MariaDB-specific changes. A table with the measured result per file goes here after the run.

## Design: `_server_flavor()`

```sql
CREATE FUNCTION _server_flavor() RETURNS VARCHAR(8) NOT DETERMINISTIC NO SQL
RETURN IF(@@VERSION LIKE '%MariaDB%', 'mariadb', 'mysql');
```

Plus `_server_version()` returning an integer such as 110004 for 11.4, built from `@@VERSION` (the MariaDB form can
start with `5.5.5-` on replication-compat builds: strip `5.5.5-`). Rules:

- **One install file, runtime branches** for small differences (system variables, `JSON_OBJECT` booleans, the stats
  expiry variable, `read_only`). This answers the open decision in `scope.md`: a generated variant is only worth it if
  the branches multiply; start with one file.
- **Where branches are needed:** `_bounds` and `check_unique` (stats expiry), `_run_maintenance` (read-only check),
  `_maintain_core` (metadata lock query and its documentation), `_retention_apply` (instant-column detection, optional
  `CONVERT PARTITION`), `create_parent` / `partition_data_proc` / `dump_partitioned_table_definition` (JSON booleans and
  `CAST AS JSON`), `_create_partition` (uuid7 gate, `SYSTEM_TIME` refusal), `bin/create_definer.sql` (privileges).
- A stored routine that names a system variable the server does not know fails at `CREATE`. Where that happens the
  variable must be read through dynamic SQL (`PREPARE` of a string built only when the flavor matches) so the install
  works on both servers.
- `build.sh` needs no change for the first step; if the branches grow, add `--flavor mariadb` that strips
  `-- @mysql-only` blocks.

## Porting plan (ordered)

1. Confirm the survey: run the install with `--force` and the suite on `mariadb:11.4`; fill in the two tables above.
   (This page, the runner change.)
2. Add `_server_flavor()` and `_server_version()`; get the install clean on 11.4 (items 1, 2, 6 through dynamic SQL or
   flavor branches). Gate: `sql < dist` twice, then `tap.sql`.
3. JSON option handling (items 3, 4, 5): make `test-create-partition-options`, `test-dump-definition` and
   `test-create-parent-wrapper` pass.
4. Core suites: time, id, adopt, no-pmax, show-partitions, gap fill, undo, partition-data. Fix `PARTITIONS` format
   differences found (item 10, 14).
5. Retention: `EXCHANGE PARTITION`, instant-column behaviour, archive table reuse (items 8, 9); evaluate `CONVERT
   PARTITION ... TO TABLE` (item 16).
6. Safety checks: read-only (item 6), long-transaction (item 7), event scheduler (item 19), refusal of `SYSTEM_TIME`
   tables (item 23).
7. Privileges and shell tests: `create_definer.sql` for MariaDB, `mariadb` client in the shell tests (item 18).
8. uuid7: keep refusing; native `UUID` column as a later, separate feature (item 11).
9. Add `mariadb:11.4` (then `10.11`) to CI and `docs/testing.md`; update FAQ, README, `architecture.md`.

Effort estimate (predicted): items 1 to 6 are about two to three days; JSON and retention another two to three; shell
tests and privileges one to two; uuid7 stays out of scope. Total about one working week for 11.4, a smaller
increment for 10.11 (no `UUID` type, `JSON_KEYS` absent before 10.9, which makes the options validator fail there).

## Features worth using on MariaDB

- `CREATE OR REPLACE PROCEDURE/FUNCTION`: shorter installs, but `DROP ... IF EXISTS` already works on both; low value.
- `DROP PARTITION IF EXISTS`, `ADD PARTITION IF NOT EXISTS`: idempotent maintenance retries.
- `EXCHANGE PARTITION ... WITHOUT VALIDATION`: skips the row scan when the data is known to fit.
- `CONVERT PARTITION ... TO TABLE`: archive in one step.
- `INTERVAL` / `AUTO` partitions (11.2+) and `SYSTEM_TIME` partitions: alternatives; the manager should detect and not touch them.
- Native `UUID` type (10.7+): a possible uuid7 route, only after bounds round trip is measured.

## Procedure to finish the survey

Containers must be named `mpm-*-maria` and removed with `docker rm -fv`; start a run only when no other `mpm-`
container is running.

1. `docker run -d --name mpm-mariadb-11-4-maria --memory 900m -e MARIADB_ROOT_PASSWORD=mpm-test mariadb:11.4 --innodb-buffer-pool-size=64M --performance-schema=ON`
2. `./build.sh`, then `docker exec -i -e MYSQL_PWD=mpm-test mpm-mariadb-11-4-maria mariadb -uroot -h127.0.0.1 --force --batch < dist/mysql_partman--0.8.0.sql 2>&1 | grep ERROR`
3. For a per-file table, run `MPM_TAG=maria MPM_IMAGES="mariadb:11.4" bash tests/run.sh` after the install is fixed, or use the `--force` run of each test file through `tests/lib.sh` (`run_test_file`).
4. Confirm `MPM_TAG=maria MPM_IMAGES="mysql:8.0.39" bash tests/run.sh` still passes.
