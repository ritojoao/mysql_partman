# Design: hot, warm and cold tiers (1.1.0)

Status: design, not yet implemented.

## Goal

Keep old partitions cheap without losing them. Three tiers, one pipeline:

| Tier | Where the data lives | Already in 1.0.0 |
| --- | --- | --- |
| hot | partition of the managed table | yes |
| warm | archive table `<table>_<partition>` (plain table, optionally in `retention_schema`) | yes: `retention_keep_table = 1` runs `ALTER TABLE ... EXCHANGE PARTITION` |
| cold | files in object storage (Aurora MySQL: S3) or in a directory | no, only a manual recipe in [managed_services.md](managed_services.md#exporting-an-archived-partition-to-s3) |

MySQL can turn a partition into a table: `EXCHANGE PARTITION` swaps a partition with an empty table of the same
shape, no data is copied. That is the warm tier. This design adds the cold tier and the moves between tiers.

## What the servers can do

- Aurora MySQL: `SELECT ... INTO OUTFILE S3 's3-<region>://<bucket>/<prefix>'` with `FORMAT CSV [HEADER]` or
  `FORMAT TEXT`. It needs the cluster parameter `aws_default_s3_role` and the privilege `SELECT INTO S3`. The
  statement does **not** write Parquet and does not compress. Parquet only exists in the snapshot export, which
  works on a whole snapshot.
- MySQL and MariaDB (self-managed): `SELECT ... INTO OUTFILE '<path>'`, limited by `secure_file_priv`.
- RDS for MySQL, Cloud SQL, Azure: no server-side export to object storage. Use the client path below.

So: CSV and TEXT are server-side. Parquet is client-side, through a script that reads the archive table and writes
Parquet, then reports back to the manifest.

## Pieces

### 1. Columns in `part_config` (trailing, additive)

| Column | Type | Meaning |
| --- | --- | --- |
| `export_target` | `VARCHAR(512) NULL` | Where to export. `s3-<region>://bucket/prefix` or `file:///dir/prefix`. NULL = no cold tier. |
| `export_format` | `VARCHAR(8) NOT NULL DEFAULT 'csv'` | `csv` or `text`. |
| `export_warm_retention` | `VARCHAR(32) NULL` | Interval the archive table stays after its export is verified, for example `7 days`. NULL = keep the archive table until someone drops it. `0` is not allowed: use `'1 day'` or more. |

### 2. Table `part_export` (manifest, one row per exported partition)

`parent_schema`, `parent_table`, `partition_name`, `archive_schema`, `archive_table`, `target_uri` (object prefix
or file path actually written), `format`, `rows_table` (COUNT(*) before), `rows_exported`, `status`
(`exported`, `verified`, `failed`), `error` TEXT NULL, `started_at`, `finished_at`. Unique key on
`(parent_schema, parent_table, partition_name, format)`.

### 3. Routines (public, new)

- `export_partition(IN p_table VARCHAR(261), IN p_partition VARCHAR(64), IN p_options JSON)`
  Exports one partition. Source is the archive table when it exists, else the live partition
  (`SELECT * FROM t PARTITION (p)`). Options: `target` (overrides `export_target`), `format`, `dry_run`
  (returns the statement and writes nothing), `overwrite` (default 0). It counts rows first, runs the
  `SELECT ... INTO OUTFILE`, compares `ROW_COUNT()` with the count, writes the manifest and `part_log`. A mismatch sets
  `status = 'failed'` and changes nothing else. It never drops anything.
- `export_pending(IN p_table VARCHAR(261))` Exports every archive table of the parent that has no `verified` row.
  NULL = all managed tables with `export_target`.
- `record_export(IN p_table, IN p_partition, IN p_options JSON)` Registers an export made outside the server
  (the Parquet script). Options: `target`, `format`, `rows`. It compares `rows` with `COUNT(*)` of the archive
  table and sets `verified` or `failed`. Same manifest, same warm-drop rule.

### 4. Maintenance integration

`run_maintenance`, after retention, for every table with `export_target` set:

1. `export_pending` for the table.
2. For each `verified` row whose `finished_at` is older than `export_warm_retention` and whose archive table still
   exists: `DROP TABLE` the archive table, log it in `part_log`. Never without a `verified` row, never when the
   row count of the manifest differs from the table.

A failure in the export is logged and does not stop the other tables or the next steps of the same run.

### 5. Client-side Parquet: `bin/export_parquet.sh`

Reads the archive table through DuckDB (`mysql` extension), writes `COPY ... TO '<target>' (FORMAT parquet,
COMPRESSION zstd)` to S3 or a local path, then calls `partman.record_export(...)` with the row count. Works on any
MySQL or MariaDB, RDS included. Needs `duckdb` on the PATH. The password comes from `--defaults-file` or
`MYSQL_PWD`, never from an argument (same rule as `bin/dump_partition.sh`). `--dry-run` prints the plan.

## Safety rules

- Nothing is dropped before `status = 'verified'` and an equal row count.
- `export_partition` refuses to overwrite an existing manifest row unless `overwrite` is set.
- Privileges: the routines run with the caller's privileges, as the rest of the schema does. On Aurora the caller
  needs `SELECT INTO S3`. A missing privilege is a `failed` row with the server error, not a crash.
- A table with `retention_keep_table = 0` has no warm tier: exports then read the live partition and the
  retention drop must wait. `export_pending` therefore only looks at archive tables; exporting a live partition is
  an explicit `export_partition` call.

## Out of scope

- Reading cold data back (restore). The doc shows how: `LOAD DATA FROM S3` on Aurora, `LOAD DATA INFILE` elsewhere.
- Server-side Parquet on Aurora (not supported by the server).
- Compression of the CSV (Aurora does not support it; the Parquet script does).

## Tests

Aurora cannot run on a laptop, so the S3 statement is tested as text (`dry_run`). The same code path runs for real
against `file:///` targets, using the `secure_file_priv` directory of the test container. The manifest, the
verification, the warm drop and the failure paths run against the five images of the CI matrix.
