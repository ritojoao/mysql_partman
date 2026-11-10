-- mysql_partman 0.3.0 -> 0.4.0: no table changes.
-- Version 0.4.0 adds routines (inspection and manual operations) and the views partman.partitions
-- and partman.status. part_config and part_log keep their layout, so there is nothing to apply here:
-- install dist/mysql_partman--0.4.0.sql straight over 0.3.0 (routines and the event are replaced,
-- tables and data are kept).
--   mysql -u root -p < dist/mysql_partman--0.4.0.sql
-- This file exists so that every release has an update file and the chain 0.2.0 -> 0.3.0 -> 0.4.0 is complete.

DO 0;
