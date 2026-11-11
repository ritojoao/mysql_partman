-- 02-id-range.sql
-- Partitions by id range on a BIGINT column: one partition per 1000 ids.
-- Needs: mysql_partman installed (dist/mysql_partman--0.9.0.sql).
-- Run:   mysql < examples/02-id-range.sql
-- Creates schema partman_example_2 and drops it at the end.

DROP SCHEMA IF EXISTS partman_example_2;
CREATE SCHEMA partman_example_2;

CREATE TABLE partman_example_2.orders (
  id     BIGINT NOT NULL,
  amount DECIMAL(10,2) NOT NULL,
  PRIMARY KEY (id)
);

CALL partman.create_parent('partman_example_2.orders', 'id', 'id', '1000', 3);
CALL partman.show_partitions('partman_example_2.orders', 'ASC');

-- Fill past the first partitions.
INSERT INTO partman_example_2.orders (id, amount) VALUES (1, 10.00), (999, 5.50), (1500, 20.00), (2500, 7.25);

-- Maintenance follows MAX(id): it adds partitions so premake stays ahead of the highest id.
CALL partman.run_maintenance_table('partman_example_2.orders', NULL, 0);
CALL partman.show_partitions('partman_example_2.orders', 'ASC');

-- Which partition holds an id?
CALL partman.show_partition_name('partman_example_2.orders', '1500');

-- Retention by id: keep the last 2000 ids; preview the drop.
UPDATE partman.part_config SET retention = '2000', retention_keep_table = 0
 WHERE table_schema = 'partman_example_2' AND table_name = 'orders';
CALL partman.drop_partition_id('partman_example_2.orders', NULL, NULL, NULL, 1);

CALL partman.config_cleanup('partman_example_2.orders');
DROP SCHEMA partman_example_2;
