# Dropping very large partitions

Status: design only. Nothing in this note is implemented. Target: 0.9.0 or later.

Retention in mysql_partman either runs `ALTER TABLE ... DROP PARTITION` or, with `retention_keep_table = 1`
(the default), runs `EXCHANGE PARTITION` into an archive table and then `DROP PARTITION` on the now empty
partition (see `sql/procedures/_retention_apply.sql`). This works well for partitions of a few GB. For partitions of
tens or hundreds of GB, the cost of removing the data file can stall the server. This note lists where the time
goes, what others do about it, and what mysql_partman could offer.

Claims that depend on a MySQL version carry the version. Claims that are not confirmed are not stated as fact;
they are in "To verify on a server" at the end.

## What costs time in DROP PARTITION

Assume InnoDB with `innodb_file_per_table = ON`. Each partition is its own `.ibd` file.

1. Metadata lock (MDL). `DROP PARTITION` takes an exclusive MDL on the whole table, not on one partition. It
   waits for every open transaction that touched the table, and while it waits, new queries queue behind it.
   This is the same for all 8.0, 8.4 and 9.x releases. The wait is the larger risk in production. mysql_partman
   already pre-checks long transactions and sets `lock_wait_timeout` for this reason.
2. Unlink of the `.ibd` file. When the partition is dropped, InnoDB deletes the file. On a very large file the
   unlink can take seconds or more on ext4 and XFS, because the filesystem frees all extents in one call. While
   this runs, the session is inside the DDL and the table stays locked. Whether other tables are also stalled by
   the InnoDB dictionary latch during the unlink depends on the version (see "To verify on a server").
3. Buffer pool eviction. Pages of the dropped tablespace must leave the buffer pool. Before 8.0.23 this was a
   scan of the pool done during the drop. From 8.0.23 the work is reduced: the drop no longer scans the whole
   pool in the foreground, and the pages are removed lazily or in the background. The exact behaviour per
   release is in "To verify on a server".
4. Adaptive hash index (AHI). Entries that point into the dropped pages must be removed. With a large buffer
   pool and AHI on, this adds time to the drop. Turning AHI off (`innodb_adaptive_hash_index = OFF`) removes this
   cost, and it is a global setting with its own trade-offs.
5. Replicas. The `DROP PARTITION` is written to the binary log and replays on every replica with the same cost.
   The replica applier thread is blocked for the duration, so replication lag grows by that amount. In a source
   with several replicas, the unlink happens on each host, at about the same time.

`EXCHANGE PARTITION` does not have the unlink cost. It swaps file names and metadata. It still needs the
exclusive MDL, but only for a short time. It is refused on tables with columns added or dropped INSTANT
(MySQL 8.0.29 and later); `_retention_apply` already detects this case.

## Options in use

### (a) Hard link before the drop

Idea: make the unlink cheap by giving the `.ibd` file a second name first.

```
ln /var/lib/mysql/<schema>/<file>.ibd /var/lib/mysql/<schema>/<file>.ibd.hl
mysql -e 'DROP TABLE <schema>.<table>'          # removes one name only: fast
# now shrink the file in steps, then remove the last name
truncate -s -1G /var/lib/mysql/<schema>/<file>.ibd.hl   # repeat, with a sleep between steps
rm /var/lib/mysql/<schema>/<file>.ibd.hl
```

The drop only removes one directory entry, so the server returns quickly. The real freeing of blocks is done
by `truncate` in small steps that the operator controls. Operators of large MySQL fleets describe this practice
in public; it is not part of MySQL itself and no MySQL tool ships it.

Limits:

- Needs shell access to the datadir on the database host. Not possible on RDS, Aurora, Cloud SQL or any
  service without host access.
- The link must be on the same filesystem as the file. A symlinked tablespace or a separate data directory
  (`DATA DIRECTORY`) needs care.
- It is easy to link the wrong file. The file name must be tied to the table being dropped.
- The DROP replicates, so the same steps are needed on every replica, on each host.
- Between the drop and the end of the truncate loop the space is still used on disk.

### (b) Exchange first, drop the archive table later

`retention_keep_table = 1` already does this. The managed table holds its MDL only for the `EXCHANGE`
(metadata swap) and for the `DROP PARTITION` of an empty partition. The big file now belongs to a plain
archive table `<table>_<partition>`. That table can be dropped when load is low, with its own short MDL (on a
table nobody reads), and with the hard link trick if the host allows it.

Cost: the archive table keeps using disk until it is dropped. `retention_keep_index = 0` drops its secondary
indexes, but InnoDB keeps the freed pages inside the `.ibd` file for reuse: the file does not shrink, so this
does not make the later drop cheaper. Only a rebuild (`OPTIMIZE TABLE`) returns space before the drop, and a
rebuild of a very large table is itself I/O heavy.

This is the supported path in this design.

### (c) Empty the partition with DELETE batches first

`DELETE ... LIMIT n` in a loop until the partition is empty, then `DROP PARTITION` on a small file. It is slow,
writes a lot of binary log and undo, and creates replication lag in proportion to the data volume. Purge lag
(history list length) grows. It is usually worse than (a) or (b).

It is acceptable when: the partition is small enough that the DELETE finishes in a window you accept, the
table is on a managed service with no host access, the binary log volume is not a concern, and the data
must be removed row by row (for example for audit reasons). The batches must use the partition key so each
statement stays inside one partition.

### (d) TRUNCATE PARTITION

`ALTER TABLE ... TRUNCATE PARTITION p` removes all rows of the partition and keeps the partition. In InnoDB
it drops and recreates the partition's tablespace, so the file unlink cost is the same as in a drop. It also
takes the MDL on the table. It gives no gain for a partition that will be dropped anyway, and it is not
used by mysql_partman. It is only useful when the partition must stay in the definition.

## Proposal for mysql_partman

Nothing here is written yet.

1. Supported path: (b). Keep `retention_keep_table = 1`. Add a runbook section (in `docs/best_practices.md`, under
   "Retention: drop, or exchange then drop") that says: for partitions above about 50 GB (a starting value to
   be tested, not a measured limit), leave the archive table in place, and drop it with a scheduled job off peak.
2. Optional helper `bin/slow_drop_table.sh` (not written now). Run on the database host with access to the
   datadir. Steps:
   1. Read `innodb_file_per_table`, `datadir` and the table's tablespace file through the client.
   2. Create the hard link to the `.ibd`.
   3. Drop the archive table through the client (`DROP TABLE`).
   4. Truncate the link in steps of N MB with a sleep of S seconds between steps. Defaults to be chosen after
      tests.
   5. Remove the link.
   6. Log each step to stdout; on error, stop and leave the link in place for the operator.
3. Safety checks of the helper:
   - `innodb_file_per_table = ON` and the table has its own `.ibd` (not the system or a general tablespace).
   - The file belongs to the table being dropped. Check the path in `information_schema.INNODB_TABLES` /
     `INNODB_DATAFILES` against the table name before linking.
   - The link is on the same filesystem as the file (compare `stat` device ids).
   - Refuse when the host is a managed service (no datadir access, or `@@basedir` and `@@datadir` not readable).
   - Refuse when the table is not an archive table of mysql_partman (name matches `<table>_<partition>` in
     `part_log`) unless an explicit flag is given.
   - Dry-run mode that prints the commands.
   - Warn that the DROP replicates, and that the same helper has to be run on every replica, in a way that
     the link exists on each host before the DROP reaches it. See open question 2.
4. Open idea: a setting `retention_drop_delay` (hours). With it, retention exchanges the partition into the
   archive table and the archive table is dropped by maintenance only after N hours, in a window the user
   chooses. It would need a place to remember when the archive was created (a new column or a `part_log`
   lookup). It is not decided whether it belongs in mysql_partman, which today never drops its own archive
   tables (the user owns them).

## Managed services (RDS, Aurora, Cloud SQL)

There is no file access, so (a) is not possible. What can be done:

- Use (b): exchange into an archive table, then `DROP TABLE` the archive table during low traffic. The
  unlink stall still happens, but on a table that no query uses. It no longer blocks the managed table.
- Watch replica lag and, on Aurora, the volume behavior (storage is shared; see "To verify on a server").
- Split large partitions: a shorter interval (daily rather than monthly) gives smaller files and a smaller
  stall at drop time. This is the most robust fix on a managed service, and it is a design choice made when
  the table is created.
- (c) can be used for small remnants, with the cost listed above.

## Open questions

1. Where does the threshold for "very large" belong: a documented rule of thumb, or a setting (for example a
   size check that logs an alert before dropping a partition above N GB)?
2. How does a helper run on every replica in order? A replica runs the DROP when it reads the event, so the link
   must be created on the replica before that. An alternative is to stop the applier, run the helper on each
   host, and restart it. Both need operator tooling mysql_partman does not have.
3. Should `retention_drop_delay` exist, or is a cron job on the archive tables enough?
4. Should the helper be in `bin/` at all, given that it needs host access and the project is pure SQL?
5. Does a `lock_wait_timeout` on the archive `DROP TABLE` help or hurt (a failed drop leaves the table)?

## To verify on a server

Each item needs a test on a real server, per version (8.0, 8.4, 9.x), before it is written as fact in the docs.

- Whether the `.ibd` unlink in `DROP PARTITION` happens while a dictionary or table lock is held, and whether
  queries on other tables stall during it, for 8.0, 8.4 and 9.x.
- What changed in 8.0.23 for buffer pool handling on drop (lazy or background removal of pages), and whether
  it covers `DROP PARTITION`, `DROP TABLE` and `TRUNCATE` equally.
- The size of the AHI cost on drop for a pool of 64 GB or more, with AHI on.
- Whether `EXCHANGE PARTITION` holds the exclusive MDL only briefly, with no file copy, for tables with
  `ROW_FORMAT` and compression variants.
- Whether `DROP TABLE` on the archive table behaves the same as `DROP PARTITION` for the unlink stall.
- That a hard link to an `.ibd` file is safe while the server has the file open: the server keeps its own
  open descriptor, and the drop removes only the name it knows. Check that no step of the drop fails when
  the link count is 2, on ext4 and XFS.
- That `truncate -s` on the link leaves the server unaffected (the file is no longer in the dictionary).
- Replica behavior: the apply time of the DROP, and lag, with and without the link on the replica.
- Aurora and RDS: whether the unlink cost shows at all (storage layer differs) and which metric shows it.
- That dropping secondary indexes of the archive table leaves the `.ibd` size unchanged on 8.0, 8.4 and 9.x.
- Whether `innodb_file_per_table`, `DATA DIRECTORY` and general tablespaces change the file path rules used in
  the helper checks.
