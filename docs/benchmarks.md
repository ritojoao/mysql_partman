# Benchmarks

A repeatable measurement of `run_maintenance()` over many tables and partitions. It is a sizing aid, not a
performance guarantee: the numbers depend on the machine, the server version and its settings.

## Method

`tests/bench/bench-maintenance.sh [N]` (default `N = 50`):

1. Starts one `mysql:8.4` container (`mpm-bench-<pid>`, 900 MB memory limit, `innodb_buffer_pool_size=64M`)
   and installs `dist/mysql_partman--1.2.0.sql`.
2. Creates `N` empty InnoDB tables `bench.t1` to `bench.tN` with a `DATETIME` control column.
3. Registers each with `create_parent(..., 'time', '1 day', 1)`, then raises `premake` in `part_config` to 30
   (`MPM_BENCH_PREMAKE`), so the first maintenance run has real work.
4. Times `CALL partman.run_maintenance()` twice: run 1 creates the missing partitions, run 2 finds nothing to do.
5. Counts partitions in `information_schema.PARTITIONS` after each step and checks `part_log` for `error` rows.
6. Removes the container and its anonymous volumes, and prunes untagged images, even on failure (`trap EXIT`).

Command, from WSL:

```
bash tests/bench/bench-maintenance.sh 5
bash tests/bench/bench-maintenance.sh 50
```

Environment variables: `MPM_BENCH_PREMAKE` (default 30), `MPM_BENCH_IMAGE` (default `mysql:8.4`; `mariadb:*` images are
supported, the script picks the `mariadb` client and `MARIADB_ROOT_PASSWORD`).

## Results

Machine: WSL2, Docker Desktop. Server 8.4.13. Daily interval, premake 30, tables empty, one run each.

| tables | partitions after create_parent | run 1 (creates) | partitions after run 1 | run 2 (no work) |
|---|---|---|---|---|
| 5 | 15 | 2.21 s | 160 | 0.19 s |
| 50 | 150 | 27.61 s | 1600 | 0.63 s |

Same run with `MPM_BENCH_IMAGE=mariadb:11.4` (server 11.4.13), 5 tables: run 1 took 2.08 s (160 partitions),
run 2 took 0.19 s. 50 tables: run 1 took 13.06 s (1600 partitions), run 2 took 0.53 s. No `part_log` errors in either.

Run 1 created 145 partitions for 5 tables and 1450 for 50, about 15 to 19 ms per partition. The cost grows roughly
linearly with the number of partitions created. Run 2 only inspects each table and costs a fraction of a second.

## Limits

- Wall time is measured by the shell around `docker exec mysql ...`, so it includes about 0.1 s of client start
  and connection. It matters only for run 2.
- Single run per size, no warm-up and no repetition: expect noise of several percent, more on Docker Desktop.
- Tables are empty. Operations that touch existing rows (retention drops, partitions that hold data) are not
  measured; their time depends on the data volume.
- No concurrent load, no replication, no retention drops, a 64 MB buffer pool and a container limited to 900 MB.
- `maintenance_wait` stays at its default of 0. A larger value adds that many seconds between tables.
- Only MySQL 8.4.13 and MariaDB 11.4.13 are measured. Other versions are not.

## How to read it

- Compare runs on the same machine; use the seconds per created partition to estimate a first run on a new
  schema, for example the `premake` increase you plan.
- The steady state matters more: run 2 approximates an hourly run where nothing is due. Keep it well under the
  event interval (see `run_maintenance_event` in [mysql_partman.md](mysql_partman.md)).
- If run 1 grows faster than linearly with partitions, look at metadata locks and `long_trx_threshold` skips in
  `part_log` ([monitoring.md](monitoring.md), [concurrency.md](concurrency.md)).
