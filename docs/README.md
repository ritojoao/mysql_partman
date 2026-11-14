# Documentation index

Pages grouped by purpose. The project front door is the [README](../README.md).

## Start here

- [quickstart.md](quickstart.md): install to first managed table in a few minutes.
- [usage.md](usage.md): long-form usage guide with every option, layout and setting.
- [faq.md](faq.md): short answers.
- [mysql_partman_howto.md](mysql_partman_howto.md): worked examples.

## Reference

- [mysql_partman.md](mysql_partman.md): reference for every object in the `partman` schema.
- [architecture.md](architecture.md): how the pieces fit and which DDL runs.
- [best_practices.md](best_practices.md): MySQL partitioning practices behind the design.
- [scope.md](scope.md): what is in, what is out, and what each release delivered.
- [pg_partman_comparison.md](pg_partman_comparison.md): map from pg_partman to mysql_partman.
- [parity.md](parity.md): item-by-item gap matrix against pg_partman.
- [api_stability.md](api_stability.md): public API, internal objects and the change policy.

## Operations

- [troubleshooting.md](troubleshooting.md): runbook with symptom, check and fix for the common problems.
- [cookbook.md](cookbook.md): recipes for change interval, restore, pause, failover and uninstall.
- [monitoring.md](monitoring.md): views, queries and alerts.
- [log_and_errors.md](log_and_errors.md): every `part_log` action and status, and every error message.
- [concurrency.md](concurrency.md): locks, metadata locks, online schema change tools and backups.
- [replication.md](replication.md): replicas, failover and Group Replication.
- [managed_services.md](managed_services.md): RDS, Aurora, Cloud SQL and Azure.
- [tiered_storage.md](tiered_storage.md): hot, warm and cold storage: archive tables, exports to S3 or a directory, Parquet, manifest and restore.
- [mariadb.md](mariadb.md): MariaDB support: status, known differences, what the suite skips.

## Migration

- [migrate_to_partman.md](migrate_to_partman.md): partitioning a table that already has data (including `convert_verify` and `convert_cutover`), and the way back.
- [upgrading.md](upgrading.md): moving between mysql_partman versions.

## For contributors

- [development.md](development.md): development rules and the work plan.
- [design_time_encoder.md](design_time_encoder.md): design and steps for a user-supplied time encoder and decoder.
- [design_large_drop.md](design_large_drop.md): design note on dropping very large partitions (exchange first,
  hard link helper proposal, claims to verify on a server).
- [design_tiered_storage.md](design_tiered_storage.md): design of the hot, warm and cold tiers and the export routines.
- [testing.md](testing.md): the test suite.
- [benchmarks.md](benchmarks.md): maintenance benchmark with many tables and partitions, and measured results.
- [release.md](release.md): release checklist and `bin/release-check.sh`.
- [../CONTRIBUTING.md](../CONTRIBUTING.md): how to contribute.
