DROP PROCEDURE IF EXISTS create_partition;

DELIMITER $$

-- Put a table under management, with options. The partition type comes from the column:
-- DATE, DATETIME and TIMESTAMP are time (TIMESTAMP: RANGE (UNIX_TIMESTAMP(col)), session time zone
-- stored in part_config.time_zone), integer types are id, an integer with option epoch is time, as is a
-- CHAR/VARCHAR with option text_format, as is an integer or CHAR/VARCHAR with options time_encoder and
-- time_decoder; BINARY(16) with option uuid holds UUIDv7 (or v1) values.
--   p_table    'schema.table', empty and unpartitioned, or already partitioned
--              by RANGE COLUMNS(p_control) with pmax VALUES LESS THAN (MAXVALUE) last
--   p_interval as in create_parent
--   p_options  JSON object or NULL (defaults). Keys: premake, start_partition, offset_id,
--              date_trunc_interval, epoch, text_format, uuid, time_encoder, time_decoder (a pair of
--              functions 'schema.function', see "Custom encoder" in docs/mysql_partman.md), list, pmax,
--              automatic_maintenance,
--              infinite_time_partitions, retention, retention_keep_table, retention_keep_index,
--              retention_schema, maintenance_order, sub_partition_method, sub_partition_expr,
--              sub_partitions, partition_data_directory, datetime_string, time_zone (DATE and DATETIME
--              tables: the zone maintenance runs in; NULL follows the session), allow_copy, dry_run.
--              See docs/mysql_partman.md. Unknown keys and bad values raise 'partman: ' errors.
CREATE PROCEDURE create_partition(IN p_table VARCHAR(261), IN p_control VARCHAR(64),
                                  IN p_interval VARCHAR(32), IN p_options JSON)
BEGIN
  CALL _create_partition(p_table, p_control, NULL, p_interval, p_options, 1);
END$$

DELIMITER ;
