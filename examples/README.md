# Examples

Self-contained scripts for mysql_partman 1.2.0. Each one creates its own schema `partman_example_<n>`, shows one task and drops what it created at the end.

Install first (`mysql -u root -p < dist/mysql_partman--1.2.0.sql`), then run a script with `mysql < examples/01-daily-time-series.sql` (add `-u`/`-p` as needed; the user needs `CREATE`/`DROP` on schemas and the partman privileges).

- `01-daily-time-series.sql`: daily partitions, premake, maintenance by hand and retention with a dry run.
- `02-id-range.sql`: partitions by id range, maintenance following `MAX(id)`, retention by id.
- `03-adopt-existing-table.sql`: adopt a partitioned table and drain rows from `pmax` with `partition_data_proc`, default and `{"method":"stage"}`.
- `04-retention-and-archive.sql`: expired partitions archived into another schema with EXCHANGE.
- `05-monitoring-queries.sql`: the `status` and `partitions` views, `part_log` and the read-only procedures.
- `06-convert-plain-table.sql`: convert a plain table: copy with `partition_data_proc`, `convert_cutover` (dry run, then real) and rollback.
