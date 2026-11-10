# Security

## Reporting

Report a vulnerability privately through GitHub: Security tab, "Report a vulnerability". Please do
not open a public issue. Include the MySQL version, `SELECT partman.version()` and the steps. You
will get an answer within a week.

Only the latest release gets fixes.

## What mysql_partman runs, and as whom

mysql_partman is stored procedures, functions, views and one event in the `partman` schema. It runs
`ALTER TABLE ... REORGANIZE / DROP / EXCHANGE PARTITION`, `CREATE TABLE ... LIKE`, `ANALYZE TABLE`
and reads `information_schema` and `performance_schema`.

- Routines are `SQL SECURITY DEFINER`: they run with the privileges of the account that installed
  them, whoever calls them. Install with a dedicated account (`./build.sh --definer 'partman@localhost'`)
  that has only what maintenance needs, not with `root`.
- Anyone with `EXECUTE` on a `partman` procedure acts with the definer's privileges on every table the
  definer can alter. Grant `EXECUTE` on `partman` only to administrators.
- Anyone who can write `partman.part_config` decides which tables are maintained and which partitions
  are dropped by retention. Treat `INSERT`/`UPDATE` on it as the right to drop data.
- `retention_keep_table = 0` drops partitions for good. The default is 1 (archive by `EXCHANGE`).
- Nothing needs `SUPER`, `SYSTEM_VARIABLES_ADMIN` or `SET GLOBAL`.

## Identifiers and dynamic SQL

Table, column, partition and schema names reach dynamic SQL only through `_qi` (backtick quoting with
escaping), and bounds are produced by the planner from typed values, not copied from caller text.
A report that shows caller input reaching a statement unquoted is a vulnerability.

## Out of scope

- An account that already has `ALTER` and `DROP` on a table dropping its partitions.
- Denial of service by an administrator's own configuration (for example an interval that creates
  thousands of partitions).
