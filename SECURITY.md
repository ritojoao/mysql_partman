# Security

## Reporting

Report a vulnerability privately through GitHub private vulnerability reporting on this repository: Security tab,
"Report a vulnerability". Please do
not open a public issue. Include the MySQL version, `SELECT partman.version()` and the steps. You
will get an answer within a week.

Only the latest release gets fixes.

## What mysql_partman runs, and as whom

mysql_partman is stored procedures, functions, views and one event in the `partman` schema. It runs
`ALTER TABLE ... PARTITION BY / REORGANIZE / ADD / DROP / EXCHANGE PARTITION`, `ALTER TABLE ... ANALYZE
PARTITION`, `ALTER TABLE ... REMOVE PARTITIONING` and `DROP INDEX` on archive tables, `CREATE TABLE ... LIKE`,
`ANALYZE TABLE`, and `SELECT` on the managed tables (`MAX(control column)`, and a bounded `COUNT` of `pmax`).
It reads `information_schema` and `performance_schema`, and writes `partman.part_log`.

- The functions, procedures and views carry no `SQL SECURITY` clause, so MySQL gives them the default,
  `SQL SECURITY DEFINER`: they run with the privileges of the definer, whoever calls them. The event
  runs as its definer too. Without `--definer` the definer is the account that ran the install file;
  `./build.sh --definer 'partman@localhost'` writes that account into every routine, event and view
  instead (`dist/` is built without it). Use a dedicated account that has only what maintenance needs
  (see [Privileges](docs/architecture.md#privileges)), not `root`.
- `--definer` naming another account than the one that runs the install file needs `SET_USER_ID`
  (or `SUPER`) for that account. Without it, install as the definer itself.
- Anyone with `EXECUTE` on a `partman` procedure acts with the definer's privileges on every table the
  definer can alter. Grant `EXECUTE` on `partman` only to administrators. Application accounts get at most
  `SELECT` on `partman.status` and `partman.partitions`.
- In particular, `partition_data_proc` and `undo_partition_proc` copy rows between tables and delete them, so
  `EXECUTE` on them is read and delete access to everything the definer reaches.
- Table names in the schemas `mysql`, `sys`, `partman`, `information_schema` and `performance_schema` are
  refused. This does not protect the tables of other schemas. The check covers table names only: a
  `retention_schema` naming one of these schemas is not refused, so do not use one.
- A `part_config` row for a table in one of these schemas, written by an earlier version, is refused by every
  procedure that takes the table name, `config_cleanup` included. Remove it with `DELETE FROM partman.part_config`.
- A `time_encoder` and a `time_decoder` function must be `SQL SECURITY DEFINER`. An `INVOKER` function would run
  with the rights of the routine owner. The routines check this at registration and before every call. The check is
  not atomic with the call, so trust the owners of these functions.
- The owner account of `bin/create_definer.sql` holds `TRIGGER`, needed to see the triggers of a table. That
  privilege also allows creating and dropping triggers. An owner created by an earlier version does not have it:
  run `bin/create_definer.sql` again (with the per-schema variant, add `TRIGGER` to each grant).
- Anyone who can write `partman.part_config` decides which tables are maintained and which partitions
  are dropped by retention. Treat `INSERT`/`UPDATE` on it as the right to drop data.
- `retention_keep_table = 0` drops partitions for good. The default is 1 (archive by `EXCHANGE`).
- Nothing in the code needs `SUPER`, `SYSTEM_VARIABLES_ADMIN` or `SET GLOBAL`. Installing is another matter:
  with the binary log on, MySQL lets an account without `SUPER` create a stored function only when
  `log_bin_trust_function_creators = 1`, and fails with error 1419 otherwise. An administrator sets it before the
  install (on RDS and Aurora, in the parameter group). The functions declare `DETERMINISTIC`, `NO SQL` or
  `READS SQL DATA`, but that does not lift the rule.
- The views `partitions` and `status` read `information_schema` as the caller, and MySQL shows a table's
  partitions only to accounts with a privilege on it. A caller sees only the managed tables it can read.
- A locked definer account still runs its routines and events; dropping it breaks them.

## Identifiers and dynamic SQL

Table, column, partition and schema names reach dynamic SQL only through `_qi` (backtick quoting with
escaping), and bounds are produced by the planner from typed values, not copied from caller text.
A report that shows caller input reaching a statement unquoted is a vulnerability.

## Out of scope

- An account that already has `ALTER` and `DROP` on a table dropping its partitions.
- Denial of service by an administrator's own configuration (for example an interval that creates
  thousands of partitions).
