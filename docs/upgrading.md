# Upgrading

pg_partman upgrades with one `ALTER EXTENSION pg_partman UPDATE`. MySQL has no extension mechanism, so
mysql_partman ships a helper that does the same three steps: detect the installed version, apply the update
scripts in order, reinstall the routines from the dist file.

## Getting the files

Each GitHub release attaches `mysql_partman-X.Y.Z.tar.gz`, which holds the dist file, `updates/`, `bin/` (this upgrade
script included), `README.md`, `CHANGELOG.md`, `LICENSE`, `NOTICE` and `docs/`, plus the dist file on its own and `SHA256SUMS`. Check the
download before you use it, in the directory that holds the files:

```bash
sha256sum -c SHA256SUMS            # on macOS: shasum -a 256 -c SHA256SUMS
tar xzf mysql_partman-X.Y.Z.tar.gz && cd mysql_partman-X.Y.Z
```

The checksums are not signed: they catch a damaged or swapped download when `SHA256SUMS` comes from the release page of
the same tag. See [release.md](release.md).

## One command

```bash
bin/upgrade.sh -- -h db.example.com -u admin -p
```

Everything after `--` goes to the `mysql` client, so it carries your host, user and password prompt. The script
never takes a password itself. The script uses `$MPM_CLIENT`, else `$MYSQL`,
else `mysql`. Without `--dist`, the target version comes from the `VERSION` file. When a run fails partway, run it
again: update steps that are already applied are skipped.

```bash
bin/upgrade.sh --dry-run -- -h db.example.com -u admin -p    # list the files, apply nothing
bin/upgrade.sh --dist dist/mysql_partman--1.3.0.sql --updates updates -- -u admin -p
```

What it does:

1. Reads `SELECT partman.version()`. If schema `partman` does not exist it prints
   `partman: not installed; load the dist file instead` and exits 2.
2. Reads the target version from the dist file name (`dist/mysql_partman--X.Y.Z.sql`).
3. Follows `updates/mysql_partman--<from>--<to>.sql` from the installed version to the target. A missing link
   stops the run with a message before anything is applied. A newer installed version is refused.
4. Applies each update script, stopping at the first error, then the dist file, and prints `upgraded X -> Y`.

If the installed version already equals the target it prints `already at X` and still applies the dist file
again. The routines use DROP IF EXISTS, so repeating it is safe.

Run it against the primary only.

## Manual path

The same steps by hand. Apply the update scripts from your installed version upward, in this order, then the
dist file:

```bash
mysql -u root -p < updates/mysql_partman--0.2.0--0.3.0.sql
mysql -u root -p < updates/mysql_partman--0.3.0--0.4.0.sql    # empty placeholder
mysql -u root -p < updates/mysql_partman--0.4.0--0.5.0.sql
mysql -u root -p < updates/mysql_partman--0.5.0--0.6.0.sql
mysql -u root -p < updates/mysql_partman--0.6.0--0.7.0.sql
mysql -u root -p < updates/mysql_partman--0.7.0--0.8.0.sql    # no table changes
mysql -u root -p < updates/mysql_partman--0.8.0--0.9.0.sql    # refuses an unsupported server; three column comments, part_config.time_encoder and time_decoder, part_async_queue, part_throttle, settings test_hooks and schema_lock_wait, three setting descriptions, index ix_config_run; refuses a second run
mysql -u root -p < updates/mysql_partman--0.9.0--1.0.0.sql    # no table changes (a placeholder, `DO 0;`)
mysql -u root -p < updates/mysql_partman--1.0.0--1.1.0.sql    # refuses an unsupported server; part_config.export_target, export_format and export_warm_retention, the table part_export, the comment of part_log.action; refuses a second run
mysql -u root -p < updates/mysql_partman--1.1.0--1.2.0.sql    # no table changes (a placeholder, `DO 0;`)
mysql -u root -p < updates/mysql_partman--1.2.0--1.3.0.sql    # no table changes (a placeholder, `DO 0;`)
mysql -u root -p < dist/mysql_partman--1.3.0.sql
```

Start at the file whose `<from>` is your installed version. Check the result with `SELECT partman.version();`.

## From 1.2.0 to 1.3.0

Upgrade soon if you use `undo_partition_proc`, `partition_data_proc`, `convert_cutover`, `restore_partition` or warm
drop: 1.3.0 fixes cases where they could lose rows or updates ([CHANGELOG.md](../CHANGELOG.md)).

1. Back up schema `partman` (see Rollback).
2. Finish any `partition_data_proc`, `undo_partition_proc` or `convert_cutover` that is running, and check that no
   restore is pending. A restore left pending by 1.2.0 has no mark in 1.3.0: see [tiered_storage.md](tiered_storage.md).
3. If you installed with `bin/create_definer.sql`, run it again: the owner account now needs `TRIGGER`. With grants per
   schema, add `TRIGGER` to each grant.
4. List custom time encoders and decoders that are not `SQL SECURITY DEFINER`. Recreate each one as `DEFINER`, or the
   maintenance of its table fails:

   ```sql
   SELECT c.table_schema, c.table_name, r.ROUTINE_SCHEMA, r.ROUTINE_NAME, r.SECURITY_TYPE
     FROM partman.part_config c
     JOIN information_schema.ROUTINES r
       ON REPLACE(CONCAT(r.ROUTINE_SCHEMA, '.', r.ROUTINE_NAME), '`', '')
          IN (REPLACE(c.time_encoder, '`', ''), REPLACE(c.time_decoder, '`', ''))
    WHERE r.SECURITY_TYPE <> 'DEFINER';
   ```

5. Load `dist/mysql_partman--1.3.0.sql`, or run `bin/upgrade.sh`. `updates/mysql_partman--1.2.0--1.3.0.sql` changes no
   table (it is `DO 0;`, so running it twice is harmless); routines and the event are replaced, tables and data are kept.

No public routine, parameter or column changes. Some calls that ran before are now refused, because their result was
wrong or unsafe: tables of the system schemas, tables that are not InnoDB, keys without the control column and
`batch_interval` on a source column of another type. `bin/export_parquet.sh` now puts the schema in the file name.
The setting `raise_on_error` is new and off by default.

## From 1.1.0 to 1.2.0

1. Back up schema `partman` (see Rollback).
2. Load `dist/mysql_partman--1.3.0.sql`, or run `bin/upgrade.sh`. `updates/mysql_partman--1.1.0--1.2.0.sql` changes no
   table (it is `DO 0;`, so running it twice is harmless); routines and the event are replaced, tables and data are kept.

Version 1.2.0 only adds the option `time_zone` of `create_partition` for `DATE` and `DATETIME` tables (it uses the
existing column `part_config.time_zone`; without it nothing changes). No 1.1.0 call changes
([api_stability.md](api_stability.md)).

## From 1.0.0 to 1.1.0

1. Back up schema `partman` (see Rollback).
2. Apply `updates/mysql_partman--1.0.0--1.1.0.sql`. It adds the trailing columns `export_target`, `export_format`
   (default `csv`) and `export_warm_retention` to `part_config`, which rebuilds that small table, creates
   `part_export` (the manifest of the cold tier) and rewords the comment of `part_log.action`. It changes no managed
   table and no existing value, and refuses a second run with `partman: update 1.0.0--1.1.0 already applied`.
3. Load `dist/mysql_partman--1.3.0.sql`, or run `bin/upgrade.sh`, which does both steps. The install file is
   refused on the 1.0.0 layout with `partman: part_config has an older layout; apply updates/mysql_partman--1.0.0--1.1.0.sql first`.

Nothing is exported until you set `export_target` on a table. The new routines are `export_partition`,
`export_pending`, `record_export`, `convert_verify` and `convert_cutover`; the view `status` gains the last column
`event_scheduler`. The `partition_data_proc` and `undo_partition_proc` options gain `dry_run`. All of them are
additions: no 1.0.0 call changes ([api_stability.md](api_stability.md)). `tests/shell/test-cold-update.sh` runs this
step from the dist file of the tag `v1.0.0`.

## The "older layout" error

Loading the dist file on an old `part_config` fails with:

```
partman: part_config has an older layout; apply updates/mysql_partman--X--Y.sql first
```

It means a table change from that release step was skipped. Nothing was changed by the failed load. Apply the
named update script (or run `bin/upgrade.sh`, which applies them all in order) and load the dist file again.

The 0.8.0 to 0.9.0 update script also refuses a server older than MySQL 8.0 or MariaDB 10.11 with `partman: requires MySQL 8.0+ or MariaDB 10.11+`, the same message as the dist file, before it changes anything.

The dist file is also refused when `part_log` lacks the index `ix_config_run`, with `partman: part_log has an older layout (index ix_config_run missing); finish updates/mysql_partman--0.8.0--0.9.0.sql`. This means the 0.8.0 to 0.9.0 update stopped before its last step. Run the update again, then load the dist file.

## What the updates touch

Update scripts run DDL on `partman.part_config`, `partman.part_log` and, from 0.9.0, create `partman.part_async_queue` and `partman.part_throttle` and add the settings `test_hooks` and `schema_lock_wait` to `partman.part_settings` (and reword three setting descriptions). From 1.1.0 they also create `partman.part_export`. They never alter a managed table or
its partitions. Existing `part_config` rows keep their values and get defaults in new columns.

## Pausing the event

To keep maintenance from running in the middle of an upgrade:

```sql
ALTER EVENT partman.run_maintenance_event DISABLE;
-- upgrade
ALTER EVENT partman.run_maintenance_event ENABLE;
```

The dist file creates the event only if it does not exist, so a schedule or state you set is kept.

## Builds with a definer

If you installed a build made with `./build.sh --definer 'user@host'`, upgrade with a dist file built with the
same definer, so routines keep the same owner:

```bash
./build.sh --definer 'partman_admin@%'
bin/upgrade.sh --dist dist/mysql_partman--1.3.0.sql -- -u admin -p
```

Check the output file name before passing it to `--dist`.

## Rollback

- If no layout change happened between the two versions (no update script changed a table), reinstall the old
  dist file. Routines are replaced; data is untouched.
- If an update script changed `part_config` or `part_log`, the old routines will not match the new layout.
  Restore schema `partman` from your backup, then load the old dist file.

Take a backup of schema `partman` before upgrading:

```bash
mysqldump -u admin -p --databases partman --routines --events > partman-backup.sql
```

## Managed services

On RDS, Aurora, Cloud SQL and similar services the account usually lacks some privileges and the event
scheduler may be controlled by a parameter group. See [managed_services.md](managed_services.md) before
upgrading there.
