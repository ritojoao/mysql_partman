#!/usr/bin/env bash
# The recovery of troubleshooting.md for a cutover that crashed after the RENAME, when the application wrote to the
# table before the rollback: the SQL of that section finishes the conversion with every row.
# Usage: test-fix-docs-cutover-recovery.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-docs-cutover-recovery.sh <container>}"
source "$(dirname "$0")/../lib.sh"

drop_all() { q "DROP SCHEMA IF EXISTS app; DELETE FROM partman.part_config WHERE table_schema = 'app'" >/dev/null 2>&1; }
trap drop_all EXIT
drop_all

tap_plan 5
rows="INSERT INTO app.events (created_at) SELECT NOW() FROM information_schema.COLUMNS LIMIT"
do_sql "copy app.events, then more rows" "CREATE SCHEMA app;
  CREATE TABLE app.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id));
  $rows 500;
  CREATE TABLE app.events_new LIKE app.events;
  ALTER TABLE app.events_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
  CALL partman.create_partition('app.events_new', 'created_at', '1 month', '{\"premake\": 2}');
  CALL partman.partition_data_proc('app.events_new', 'app.events', '{\"batch_size\": 100}');
  $rows 50"
# the state a crash after the RENAME leaves (no tail copied), then a write of the application
do_sql "swap without the tail, then a write" "ALTER TABLE app.events_new AUTO_INCREMENT = 100000;
  RENAME TABLE app.events TO app.events_old, app.events_new TO app.events;
  INSERT INTO app.events (created_at) VALUES (NOW())"
# the rollback may report that the tables differ; the names are swapped back either way
q "CALL partman.convert_cutover('app.events', 'app.events_new', '{\"rollback\": true}')" >/dev/null 2>&1

block="$(awk '/^\*\*After the rollback of a crashed cutover/{s=1} s && /^```sql/{f=1; next} f && /^```/{exit} f' \
         "$MPM_TESTS_DIR/../docs/troubleshooting.md")"
if [[ -n "$block" ]] && out=$(q "$block" 2>&1); then pass "the documented recovery runs"; else fail "the documented recovery runs" "${out:-no SQL block}"; fi
eq "events is partitioned and has every row" \
   "$(q "SELECT CONCAT(COUNT(*) > 0, ' ', (SELECT COUNT(*) FROM app.events)) FROM information_schema.PARTITIONS
          WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'events' AND PARTITION_NAME IS NOT NULL")" "1 551"
eq "part_config names events" "$(q "SELECT table_name FROM partman.part_config WHERE table_schema = 'app'")" "events"
tap_finish
