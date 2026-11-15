-- mysql_partman 1.1.0 -> 1.2.0: no table changes.
-- Version 1.2.0 only adds: the option time_zone of create_partition for DATE and DATETIME tables (it uses the existing
-- column part_config.time_zone) and the crash tests. part_config, part_log, part_export and the other tables keep their
-- layout, so there is nothing to apply here: install dist/mysql_partman--1.2.0.sql straight over 1.1.0 (routines and the
-- event are replaced, tables and data are kept).
--   mysql -u root -p < dist/mysql_partman--1.2.0.sql
-- There is nothing to guard: it changes nothing, so running it twice is harmless and it never raises
-- 'partman: update 1.1.0--1.2.0 already applied' (bin/release-check.sh looks for that name).
-- This file exists so that every release has an update file and the chain 0.2.0 -> ... -> 1.2.0 is complete.

DO 0;
