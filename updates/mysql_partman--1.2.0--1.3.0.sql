-- mysql_partman 1.2.0 -> 1.3.0: no table changes.
-- Version 1.3.0 fixes routines and adds one internal procedure (_convert_gone) and the optional setting raise_on_error,
-- which has no row by default. part_config, part_log, part_export and the other tables keep their layout, so there is
-- nothing to apply here: install dist/mysql_partman--1.3.0.sql straight over 1.2.0 (routines and the event are replaced,
-- tables and data are kept).
--   mysql -u root -p < dist/mysql_partman--1.3.0.sql
-- Read "From 1.2.0 to 1.3.0" in docs/upgrading.md first: the owner account needs TRIGGER, and custom time encoders and
-- decoders must be SQL SECURITY DEFINER.
-- There is nothing to guard: it changes nothing, so running it twice is harmless and it never raises
-- 'partman: update 1.2.0--1.3.0 already applied' (bin/release-check.sh looks for that name).
-- This file exists so that every release has an update file and the chain 0.2.0 -> ... -> 1.3.0 is complete.

DO 0;
