# Hot, warm and cold storage

How old partitions stay cheap without being lost. This is the user guide. The design, its limits and the safety
rules are in [design_tiered_storage.md](design_tiered_storage.md); the exact behavior of each routine is in
[mysql_partman.md](mysql_partman.md).

- [The three tiers](#the-three-tiers)
- [What the servers can write](#what-the-servers-can-write)
- [Configure](#configure)
- [Example](#example)
- [Export by hand](#export-by-hand)
- [Aurora MySQL: S3 and CSV](#aurora-mysql-s3-and-csv)
- [Self-managed servers: a directory](#self-managed-servers-a-directory)
- [Parquet with bin/export_parquet.sh](#parquet-with-binexport_parquetsh)
- [Check the manifest](#check-the-manifest)
- [Restore](#restore)

## The three tiers

| Tier | Where the data lives | How it gets there |
| --- | --- | --- |
| hot | a partition of the managed table | normal inserts |
| warm | the archive table `<table>_<partition>`, a plain table in the same schema or in `retention_schema` | retention with `retention_keep_table = 1` |
| cold | files in object storage (Aurora MySQL: S3), in a directory, or Parquet written by a client | an export of the archive table |

MySQL can already turn a partition into a table: `ALTER TABLE ... EXCHANGE PARTITION` swaps a partition with an
empty table of the same shape and copies no data. Retention uses it, and the result is the warm tier. It exists
in every release. The cold tier is the part this guide adds: a verified copy of the archive table outside the
database, after which the archive table can go.

Nothing is dropped before the export has a `verified` row in the manifest and the row counts are equal.

## What the servers can write

- Aurora MySQL: `SELECT ... INTO OUTFILE S3` with `FORMAT CSV` or `FORMAT TEXT`, no compression. It needs the
  cluster parameter `aws_default_s3_role` and the privilege `SELECT INTO S3` *(provider)*.
- MySQL and MariaDB that you run yourself: `SELECT ... INTO OUTFILE` to a path allowed by `secure_file_priv`.
- RDS for MySQL, Cloud SQL and Azure have no server-side export to object storage *(provider)*. Use the
  Parquet script below, or the recipes in [managed_services.md](managed_services.md#exporting-an-archived-partition-to-s3).

**The Aurora server does not write Parquet.** `INTO OUTFILE S3` only writes CSV or TEXT *(provider)*. Parquet
exists in the Aurora snapshot export, which works on a whole snapshot, not on a table of the live cluster. When
you want Parquet, a client writes it: `bin/export_parquet.sh`.

## Configure

Three columns of `partman.part_config`:

| Column | Meaning |
| --- | --- |
| `export_target` | where to export: `s3-<region>://bucket/prefix` or `file:///dir/prefix`. NULL means no cold tier |
| `export_format` | `csv` (default) or `text` |
| `export_warm_retention` | how long the archive table stays after its export is verified, for example `'7 days'`. NULL keeps it until someone drops it. `0` is not accepted: use `'1 day'` or more |

They are set with `UPDATE` on `part_config`, like the other per-table settings. The exports run in
`run_maintenance`, after retention, for every table with `export_target` set. A failed export is logged in
`part_log` and does not stop the other tables.

## Example

A table kept hot for 30 days, exported to S3 as CSV after retention, and its archive table dropped seven days
after the export is verified:

```sql
CALL partman.create_partition('app.events', 'created_at', '1 day', '{"premake": 4}');   -- as in the quickstart

UPDATE partman.part_config
   SET retention              = '30 days',
       retention_keep_table   = 1,
       export_target          = 's3-eu-west-1://my-bucket/archive/app/events',
       export_format          = 'csv',
       export_warm_retention  = '7 days'
 WHERE parent_table = 'app.events';
```

From then on each maintenance run:

1. turns expired partitions into archive tables (warm);
2. exports each archive table that has no `verified` row;
3. drops an archive table whose export is `verified`, whose manifest row count equals the table and whose
   `finished_at` is older than `export_warm_retention`.

## Export by hand

```sql
-- one partition (the archive table when it exists, else the live partition)
CALL partman.export_partition('app.events', 'p20260101', NULL);

-- see the statement and write nothing
CALL partman.export_partition('app.events', 'p20260101', JSON_OBJECT('dry_run', 1));

-- override the target for one call
CALL partman.export_partition('app.events', 'p20260101',
     JSON_OBJECT('target', 's3-eu-west-1://my-bucket/other-prefix', 'format', 'csv'));

-- every archive table of the parent that has no verified row
CALL partman.export_pending('app.events');
```

`export_partition` counts the rows first, runs the `SELECT ... INTO OUTFILE`, compares the rows written with the
count and writes the manifest and `part_log`. A mismatch sets `status = 'failed'` and changes nothing else. An
existing manifest row is not overwritten unless the option `overwrite` is set. Exporting a live partition is an
explicit call: `export_pending` only looks at archive tables.

## Aurora MySQL: S3 and CSV

Set up the role and the privilege first, as in
[managed_services.md](managed_services.md#exporting-an-archived-partition-to-s3) *(provider)*. Then:

```sql
UPDATE partman.part_config
   SET export_target = 's3-eu-west-1://my-bucket/archive/app/events', export_format = 'csv'
 WHERE parent_table = 'app.events';

CALL partman.export_partition('app.events', 'p20260101', NULL);
```

The statement the routine runs is a `SELECT * ... INTO OUTFILE S3 '<target>/...' FORMAT CSV`. The file is plain
CSV: Aurora does not compress it *(provider)*. Use the `dry_run` option to read the exact statement before the
first real export. A missing privilege is a `failed` row with the server error, not a crash.

## Self-managed servers: a directory

```sql
UPDATE partman.part_config
   SET export_target = 'file:///var/lib/mysql-files/archive/app/events', export_format = 'csv'
 WHERE parent_table = 'app.events';
```

The server writes the file on its own host, so the path has to be inside `secure_file_priv`. Check it with
`SELECT @@secure_file_priv`; the directory has to exist and be writable by the server process. The same code runs
as for S3, only the target changes.

## Parquet with bin/export_parquet.sh

For Parquet, for compressed files, or for a server with no server-side export (RDS, Cloud SQL, Azure), a script
on a client host reads the archive table through [DuckDB](https://duckdb.org) and its `mysql` extension, writes
the Parquet file, and tells the server about it. It needs `duckdb` and the `mysql` client on the PATH.

```bash
bin/export_parquet.sh \
  --table app.events --partition p20260101 \
  --target s3://my-bucket/archive/app/events \
  --defaults-file ~/.partman-export.cnf --host db.example.com
```

What it does:

1. `COPY (SELECT * FROM <archive table>) TO '<target>/events_p20260101.parquet' (FORMAT parquet, COMPRESSION zstd)`;
2. counts the rows of the file it wrote, reading the file back;
3. `CALL partman.record_export('app.events', 'p20260101', '{"target": ..., "format": "parquet", "rows": N}')`.

`record_export` compares `rows` with `COUNT(*)` of the archive table and sets the manifest row to `verified` or
`failed`. After that the warm drop rule is the same as for a server-side export.

- `--table` is the managed table; the script reads `<table>_<partition>`. When the archive tables live in
  `retention_schema`, add `--archive-schema NAME`.
- `--target` is `s3://bucket/prefix` or a local directory. S3 uses the AWS credentials of the environment
  (the DuckDB credential chain: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`, `AWS_REGION` or
  `AWS_PROFILE`) *(provider)*. The S3 `COPY` was not run against a real bucket; the local path was.
- Verified with DuckDB 2.0.0 against mysql:8.4 and mariadb:11.4 (`tests/shell/test-export-parquet-real.sh`: 1000 rows,
  NULLs, accents, DECIMAL and microseconds read back unchanged). If the server certificate is self-signed, the
  `mariadb` or `mysql` client that runs the final `CALL partman.record_export` verifies it by default and fails with a
  TLS error, and the Parquet file stays written without a manifest row: pass a client option through
  `--defaults-file` (`ssl-verify-server-cert=0`) or fix the certificate, then call `record_export` by hand.
- The password never goes on the command line (`--password` is refused). Use `--defaults-file` (mode 600) or
  `MYSQL_PWD`. For DuckDB the script writes the connection to a private temporary file that is removed on exit.
- `--dry-run` prints the plan and runs nothing: no connection, no file.
- A name of 64 characters or more is shortened by retention; the script then stops and tells you to export that
  table by hand.
- Exit status: 0 done, 1 error or failed check, 2 usage, 3 `duckdb` not found, 4 `mysql` client not found.

The script never drops the archive table. Set `export_warm_retention` for that, or drop it yourself after
checking the manifest.

## Check the manifest

`partman.part_export` has one row per exported partition and format:

```sql
SELECT parent_schema, parent_table, partition_name, format, status,
       rows_table, rows_exported, target_uri, finished_at, error
  FROM partman.part_export
 WHERE parent_schema = 'app' AND parent_table = 'events'
 ORDER BY partition_name, format;
```

| `status` | Meaning |
| --- | --- |
| `exported` | written, not compared yet |
| `verified` | rows written equal `COUNT(*)` of the table; the archive table may be dropped |
| `failed` | a mismatch or a server error; `error` has the text; nothing was dropped |

Drop an archive table by hand only when its row is `verified` and `rows_table = rows_exported`.

## Restore

Reading cold data back is manual. Create a table of the same shape, then load the files.

**Aurora MySQL**, from S3, with the options that match how the file was written *(provider)*:

```sql
CREATE TABLE app.events_restore LIKE app.events_p20260101;   -- the archive table is gone

LOAD DATA FROM S3 's3-eu-west-1://my-bucket/archive/app/events/p20260101.part_00000'
  INTO TABLE app.events_restore
  FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
  LINES TERMINATED BY '\n'
  IGNORE 1 LINES;
```

The `IGNORE 1 LINES` is for a file written with a header (`FORMAT CSV HEADER`). Aurora may write a large export
as several files: load each one. List the prefix with `aws s3 ls` to see the real names.

**MySQL and MariaDB elsewhere**, from a file the server can read (`secure_file_priv`), or `LOCAL` from the client
when `local_infile` is enabled:

```sql
LOAD DATA INFILE '/var/lib/mysql-files/archive/app/events/p20260101.csv'
  INTO TABLE app.events_restore
  FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
  LINES TERMINATED BY '\n';
```

**Parquet** is read by DuckDB or any Parquet tool, for example
`duckdb -c "SELECT count(*) FROM read_parquet('events_p20260101.parquet')"`. To put it back into MySQL, read it
with DuckDB and insert through its `mysql` extension, or export it to CSV and use `LOAD DATA`.

After loading, compare `SELECT COUNT(*)` of the restored table with `rows_exported` of the manifest. To put the
rows back into the live table, load them into a partition that exists for that range (see
[cookbook.md](cookbook.md#3-restore-an-archived-partition), restore an archived partition).
