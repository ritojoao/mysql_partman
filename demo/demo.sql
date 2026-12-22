-- 1. The outage: today has no partition, so today's inserts fail.
INSERT INTO app.events (created_at, payload) VALUES (NOW(), '{"order": 1}');

-- 2. Hand the table to partman. The existing partitions and rows stay as they are.
CALL partman.create_partition('app.events', 'created_at', '1 day', '{"premake": 4, "pmax": false}');
-- The installed event runs this every hour; the demo calls it by hand.
CALL partman.run_maintenance();

-- 3. The same insert works, and the next days already have a partition.
INSERT INTO app.events (created_at, payload) VALUES (NOW(), '{"order": 1}');
SELECT partition_name, partition_description FROM information_schema.partitions
 WHERE table_schema = 'app' AND table_name = 'events' ORDER BY partition_ordinal_position;

-- 4. Keep 3 days. Older partitions become plain archive tables, not deleted rows.
UPDATE partman.part_config SET retention = '3 day' WHERE table_schema = 'app' AND table_name = 'events';
CALL partman.run_maintenance();
SHOW TABLES FROM app;

-- 5. What ran, and is it healthy?
SELECT id, action, status, LEFT(statement, 90) AS statement FROM partman.part_log ORDER BY id;
SELECT table_name, `partitions`, premade, premake, last_status, errors_24h FROM partman.status;
