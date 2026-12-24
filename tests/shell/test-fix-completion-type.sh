#!/usr/bin/env bash
# completion_type of the caller must not change the COMMITs inside the procedures: RELEASE closed the session at the
# first one, CHAIN left a transaction open that was rolled back at disconnect.
# Usage: test-fix-completion-type.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-completion-type.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 14
for ct in CHAIN RELEASE; do
  q "DROP TABLE IF EXISTS t.ct, t.ct_old, t.ct_new, t.ct_plain;
     CREATE TABLE t.ct (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, v INT);
     INSERT INTO t.ct (id) VALUES (1),(2),(3),(4),(5),(6),(7),(8),(9),(10),(11),(12),(13),(14),(15);
     CREATE TABLE t.ct_new LIKE t.ct; CREATE TABLE t.ct_plain LIKE t.ct"
  q "CALL partman.create_partition('t.ct_new', 'id', '10', '{\"premake\": 2}')" >/dev/null
  do_sql "$ct: partition_data_proc runs" "SET completion_type = '$ct'; CALL partman.partition_data_proc('t.ct_new', 't.ct', '{\"batch_size\": 5}')"
  eq "$ct: every row is copied" "$(q "SELECT COUNT(*) FROM t.ct_new")" "15"
  q "INSERT INTO t.ct (id) VALUES (16),(17),(18),(19),(20)"
  do_sql "$ct: convert_cutover runs" "SET completion_type = '$ct'; CALL partman.convert_cutover('t.ct', 't.ct_new', NULL)"
  eq "$ct: the live table has the tail" "$(q "SELECT COUNT(*) FROM t.ct")" "20"
  do_sql "$ct: undo_partition_proc runs" "SET completion_type = '$ct'; CALL partman.undo_partition_proc('t.ct', 't.ct_plain', '{\"batch_size\": 5}')"
  eq "$ct: every row is in the target" "$(q "SELECT COUNT(*) FROM t.ct_plain")" "20"
  eq "$ct: no longer managed" "$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_name IN ('ct', 'ct_new')")" "0"
done
tap_finish
