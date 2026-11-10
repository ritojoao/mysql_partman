# Test cases. Each case builds its own table in schema app.
# Time is simulated with SET timestamp, so NOW() inside the procedures follows it.

case_time_daily() {
  echo " - time, daily, DATETIME, premake 3, retention by DROP"
  q "CREATE TABLE app.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
       payload VARCHAR(32), PRIMARY KEY (id, created_at))"
  do_at "create_parent" '2026-11-10 12:00:00' \
    "CALL partman.create_parent('app.events', 'created_at', 'time', '1 day', 3)"
  eq "initial layout" "$(parts app events)" "p20261110 p20261111 p20261112 p20261113 pmax"
  eq "last bound" "$(bound app events p20261113)" "2026-11-14 00:00:00"

  q "INSERT INTO app.events (created_at) VALUES
       ('2026-11-10 08:00:00'), ('2026-11-11 09:00:00'), ('2026-11-12 10:00:00'), ('2026-11-13 23:59:59')"
  eq "pmax empty" "$(q 'SELECT COUNT(*) FROM app.events PARTITION (pmax)')" "0"

  do_at "maintenance two days later" '2026-11-12 12:00:00' "CALL partman.run_maintenance()"
  eq "premake keeps 3 ahead" "$(parts app events)" \
    "p20261110 p20261111 p20261112 p20261113 p20261114 p20261115 pmax"

  q "UPDATE partman.part_config SET retention = '2 day' WHERE table_name = 'events'"
  do_at "maintenance with retention" '2026-11-14 12:00:00' "CALL partman.run_maintenance()"
  eq "expired partitions dropped" "$(parts app events)" \
    "p20261112 p20261113 p20261114 p20261115 p20261116 p20261117 pmax"
  eq "rows left" "$(q 'SELECT COUNT(*) FROM app.events')" "2"

  local before; before=$(q "SELECT COUNT(*) FROM partman.part_log")
  do_at "maintenance again" '2026-11-14 13:00:00' "CALL partman.run_maintenance()"
  eq "idempotent: same layout" "$(parts app events)" \
    "p20261112 p20261113 p20261114 p20261115 p20261116 p20261117 pmax"
  eq "idempotent: nothing logged" "$(q 'SELECT COUNT(*) FROM partman.part_log')" "$before"
}

case_pmax_repair() {
  echo " - rows in pmax: alert and repair, guard against far-future rows"
  q "INSERT INTO app.events (created_at) VALUES ('2026-11-20 10:00:00')"
  eq "row landed in pmax" "$(q 'SELECT COUNT(*) FROM app.events PARTITION (pmax)')" "1"
  do_at "maintenance" '2026-11-14 12:00:00' "CALL partman.run_maintenance()"
  eq "alert logged" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'events'
                            AND action = 'check_pmax' AND status = 'alert'")" "1"
  eq "partitions cover the row" "$(parts app events)" \
    "p20261112 p20261113 p20261114 p20261115 p20261116 p20261117 p20261118 p20261119 p20261120 pmax"
  eq "pmax empty again" "$(q 'SELECT COUNT(*) FROM app.events PARTITION (pmax)')" "0"
  eq "row kept" "$(q 'SELECT COUNT(*) FROM app.events PARTITION (p20261120)')" "1"

  q "INSERT INTO app.events (created_at) VALUES ('2099-01-01 00:00:00')"
  do_at "maintenance with a year-2099 row" '2026-11-14 12:00:00' "CALL partman.run_maintenance()"
  eq "max_partitions_per_run alert" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'events'
                                            AND action = 'premake' AND status = 'alert'")" "1"
  eq "layout untouched" "$(parts app events)" \
    "p20261112 p20261113 p20261114 p20261115 p20261116 p20261117 p20261118 p20261119 p20261120 pmax"
  q "DELETE FROM app.events WHERE created_at = '2099-01-01 00:00:00'"
}

case_id_archive() {
  echo " - id, interval 1000, premake 2, retention by EXCHANGE into archive tables"
  q "CREATE TABLE app.items (id BIGINT NOT NULL, note VARCHAR(20), PRIMARY KEY (id))"
  do_sql "create_parent" "CALL partman.create_parent('app.items', 'id', 'id', '1000', 2)"
  eq "initial layout" "$(parts app items)" "p0 p1000 p2000 pmax"
  eq "bound" "$(bound app items p2000)" "3000"

  q "SET cte_max_recursion_depth = 10000;
     INSERT INTO app.items (id) WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 1500) SELECT n FROM s"
  do_sql "maintenance at max(id) 1500" "CALL partman.run_maintenance_table('app.items', FALSE)"
  eq "premake from max(id)" "$(parts app items)" "p0 p1000 p2000 p3000 pmax"

  q "UPDATE partman.part_config SET retention = '2000', retention_keep_table = 1 WHERE table_name = 'items'"
  q "SET cte_max_recursion_depth = 10000;
     INSERT INTO app.items (id) WITH RECURSIVE s (n) AS (SELECT 1501 UNION ALL SELECT n + 1 FROM s WHERE n < 5500) SELECT n FROM s"
  eq "rows past 4000 in pmax" "$(q 'SELECT COUNT(*) FROM app.items PARTITION (pmax)')" "1501"
  do_sql "maintenance at max(id) 5500" "CALL partman.run_maintenance_table('app.items', FALSE)"
  eq "pmax alert" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'items' AND status = 'alert'")" "1"
  eq "layout after premake and retention" "$(parts app items)" "p3000 p4000 p5000 p6000 p7000 pmax"
  eq "pmax empty" "$(q 'SELECT COUNT(*) FROM app.items PARTITION (pmax)')" "0"
  eq "rows left" "$(q 'SELECT COUNT(*) FROM app.items')" "2501"
  eq "archive tables" "$(q "SELECT GROUP_CONCAT(CONCAT(t.TABLE_NAME, ':', p.PARTITION_NAME IS NULL) ORDER BY t.TABLE_NAME)
                             FROM information_schema.TABLES t JOIN information_schema.PARTITIONS p USING (TABLE_SCHEMA, TABLE_NAME)
                            WHERE t.TABLE_SCHEMA = 'app' AND t.TABLE_NAME LIKE 'items\\_p%'")" \
    "items_p0:1,items_p1000:1,items_p2000:1"
  eq "archived rows" "$(q 'SELECT (SELECT COUNT(*) FROM app.items_p0), (SELECT COUNT(*) FROM app.items_p1000), (SELECT COUNT(*) FROM app.items_p2000)')" \
    "$(printf '999\t1000\t1000')"
}

case_dry_run() {
  echo " - dry run"
  q "CREATE TABLE app.dry (id INT NOT NULL PRIMARY KEY)"
  do_sql "create_parent" "CALL partman.create_parent('app.dry', 'id', 'id', '10', 1)"
  q "UPDATE partman.part_config SET premake = 3 WHERE table_name = 'dry'"
  do_sql "dry run" "CALL partman.run_maintenance_table('app.dry', TRUE)"
  eq "layout unchanged" "$(parts app dry)" "p0 p10 pmax"
  eq "statement logged" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'dry'
                                AND status = 'dry_run' AND statement LIKE '%REORGANIZE PARTITION pmax%'")" "1"
  do_sql "real run" "CALL partman.run_maintenance_table('app.dry', FALSE)"
  eq "layout applied" "$(parts app dry)" "p0 p10 p20 p30 pmax"
}

case_adopt_monthly() {
  echo " - adopt an existing monthly DATE layout"
  q "CREATE TABLE app.sales (sold_on DATE NOT NULL, amount INT)
       PARTITION BY RANGE COLUMNS (sold_on) (
         PARTITION p202610 VALUES LESS THAN ('2026-11-01'),
         PARTITION p202611 VALUES LESS THAN ('2026-12-01'),
         PARTITION pmax VALUES LESS THAN (MAXVALUE))"
  q "INSERT INTO app.sales VALUES ('2026-10-15', 1), ('2026-11-09', 2)"
  do_at "create_parent" '2026-11-10 12:00:00' \
    "CALL partman.create_parent('app.sales', 'sold_on', 'time', 'monthly', 2)"
  eq "premade months" "$(parts app sales)" "p202610 p202611 p202612 p202701 pmax"
  eq "DATE bound" "$(bound app sales p202701)" "2027-02-01"
  eq "rows untouched" "$(q 'SELECT COUNT(*) FROM app.sales')" "2"
}

case_rejections() {
  echo " - create_parent rejects what it cannot manage"
  q "CREATE TABLE app.full (id INT PRIMARY KEY); INSERT INTO app.full VALUES (1)"
  raises "non-empty table" "not empty" "CALL partman.create_parent('app.full', 'id', 'id', '10', 1)"

  q "CREATE TABLE app.nopmax (id INT NOT NULL PRIMARY KEY)
       PARTITION BY RANGE COLUMNS (id) (PARTITION p0 VALUES LESS THAN (100))"
  raises "no pmax" "pmax" "CALL partman.create_parent('app.nopmax', 'id', 'id', '100', 1)"

  q "CREATE TABLE app.hashed (id INT NOT NULL PRIMARY KEY) PARTITION BY HASH (id) PARTITIONS 2"
  raises "HASH partitioned" "RANGE COLUMNS" "CALL partman.create_parent('app.hashed', 'id', 'id', '100', 1)"

  q "CREATE TABLE app.parent (id INT PRIMARY KEY);
     CREATE TABLE app.child (id INT PRIMARY KEY, parent_id INT, FOREIGN KEY (parent_id) REFERENCES app.parent (id))"
  raises "foreign key" "foreign key" "CALL partman.create_parent('app.child', 'id', 'id', '10', 1)"
  raises "referenced by a foreign key" "foreign key" "CALL partman.create_parent('app.parent', 'id', 'id', '10', 1)"

  q "CREATE TABLE app.uk (id INT PRIMARY KEY, created_at DATETIME NOT NULL)"
  raises "unique key without the column" "PRIMARY KEY must include" \
    "CALL partman.create_parent('app.uk', 'created_at', 'time', '1 day', 1)"
  eq "no config left behind" "$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_name = 'uk'")" "0"

  q "CREATE TABLE app.ts (id INT NOT NULL, created_at TIMESTAMP NOT NULL, PRIMARY KEY (id, created_at))"
  raises "TIMESTAMP column" "DATE or DATETIME" "CALL partman.create_parent('app.ts', 'created_at', 'time', '1 day', 1)"
  raises "bad interval" "invalid time interval" "CALL partman.create_parent('app.uk', 'created_at', 'time', '1 fortnight', 1)"
  raises "unqualified name" "schema-qualified" "CALL partman.create_parent('events', 'created_at', 'time', '1 day', 1)"
  raises "already managed" "already managed" "CALL partman.create_parent('app.events', 'created_at', 'time', '1 day', 1)"
  raises "maintenance on unknown table" "not managed" "CALL partman.run_maintenance_table('app.nope', FALSE)"
}

case_lock_retry() {
  echo " - lock_wait_timeout and retry while another session holds a metadata lock"
  q "CREATE TABLE app.locked (id INT NOT NULL PRIMARY KEY)"
  do_sql "create_parent" "CALL partman.create_parent('app.locked', 'id', 'id', '10', 1)"
  q "UPDATE partman.part_config SET premake = 3, lock_wait_timeout = 1, lock_retries = 2, lock_retry_sleep = 1
      WHERE table_name = 'locked'"

  q "BEGIN; SELECT COUNT(*) FROM app.locked; DO SLEEP(10); COMMIT;" >/dev/null 2>&1 &
  local holder=$!
  sleep 2
  local t0=$SECONDS
  do_sql "maintenance while locked" "CALL partman.run_maintenance_table('app.locked', FALSE)"
  local took=$((SECONDS - t0))
  eq "two retries logged" "$(logs locked retry)" "2"
  eq "then an error" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'locked'
                             AND status = 'error' AND message LIKE '%errno 1205%'")" "1"
  if (( took >= 3 && took <= 8 )); then pass "gave up in ${took}s"; else fail "gave up in ${took}s, expected 3-8s"; fi
  eq "layout unchanged" "$(parts app locked)" "p0 p10 pmax"

  wait "$holder"
  do_sql "maintenance after the lock is gone" "CALL partman.run_maintenance_table('app.locked', FALSE)"
  eq "layout applied" "$(parts app locked)" "p0 p10 p20 p30 pmax"
}

case_install() {
  echo " - install objects"
  eq "event installed" "$(q "SELECT CONCAT(EVENT_NAME, ' ', INTERVAL_VALUE, ' ', INTERVAL_FIELD)
                               FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman'")" "run_maintenance_event 1 HOUR"
  eq "routines" "$(q "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'partman'")" "15"
  eq "version" "$(q 'SELECT partman.version()')" "0.2.0"
  eq "settings seeded" "$(q 'SELECT COUNT(*) FROM partman.part_settings')" "5"
}

case_settings() {
  echo " - default_premake setting"
  q "CREATE TABLE app.dflt (id INT NOT NULL PRIMARY KEY)"
  q "UPDATE partman.part_settings SET value = '2' WHERE name = 'default_premake'"
  do_sql "create_parent with NULL premake" "CALL partman.create_parent('app.dflt', 'id', 'id', '10', NULL)"
  q "UPDATE partman.part_settings SET value = '4' WHERE name = 'default_premake'"
  eq "current + 2 + pmax" "$(parts app dflt)" "p0 p10 p20 pmax"
}

run_cases() {
  q "DROP DATABASE IF EXISTS app; CREATE DATABASE app"
  case_install
  case_time_daily
  case_pmax_repair
  case_id_archive
  case_dry_run
  case_adopt_monthly
  case_rejections
  case_lock_retry
  case_settings
}
