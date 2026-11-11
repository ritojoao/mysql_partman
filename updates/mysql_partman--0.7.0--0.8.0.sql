-- mysql_partman 0.7.0 -> 0.8.0: no table changes.
-- Version 0.8.0 adds the option method (reorganize or stage) to partition_data_proc, with the options stage_table
-- and allow_triggers. part_config and part_log keep their layout, so there is nothing to apply here:
-- install dist/mysql_partman--0.8.0.sql straight over 0.7.0 (routines and the event are replaced,
-- tables and data are kept).
--   mysql -u root -p < dist/mysql_partman--0.8.0.sql
-- There is nothing to guard: it changes nothing, so running it twice is harmless and it never raises
-- 'partman: update 0.7.0--0.8.0 already applied' (bin/release-check.sh looks for that name).
-- This file exists so that every release has an update file and the chain 0.2.0 -> ... -> 0.8.0 is complete.

DO 0;
