-- mysql_partman 0.9.0 -> 1.0.0: no table changes.
-- Version 1.0.0 freezes the public API (docs/api_stability.md) and drops the "experimental" label
-- from MariaDB. part_config, part_log and the other tables keep their layout, so there is nothing to
-- apply here: install dist/mysql_partman--1.0.0.sql straight over 0.9.0 (routines and the event are
-- replaced, tables and data are kept).
--   mysql -u root -p < dist/mysql_partman--1.0.0.sql
-- There is nothing to guard: it changes nothing, so running it twice is harmless and it never raises
-- 'partman: update 0.9.0--1.0.0 already applied' (bin/release-check.sh looks for that name).
-- This file exists so that every release has an update file and the chain 0.2.0 -> ... -> 1.0.0 is complete.

DO 0;
