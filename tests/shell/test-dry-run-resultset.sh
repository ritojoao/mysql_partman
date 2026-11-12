#!/usr/bin/env bash
# run_maintenance_table(..., TRUE) returns the plan as a result set; a real run returns none.
# Usage: test-dry-run-resultset.sh <container>   (PW in the environment)
C="${1:?usage: test-dry-run-resultset.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 16
q "CREATE TABLE t.rs (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent" "CALL partman.create_parent('t.rs', 'id', 'id', '10', 1)"
q "UPDATE partman.part_config SET premake = 3 WHERE table_name = 'rs'"

out=$(mysql_client -B -e "CALL partman.run_maintenance_table('t.rs', NULL, TRUE)" 2>&1)
eq "header" "$(head -n 1 <<< "$out")" "$(printf 'action\tstatement\tmessage')"
eq "one row for the single premake step" "$(( $(wc -l <<< "$out") - 1 ))" "1"
row=$(sed -n 2p <<< "$out")
eq "action column" "$(cut -f1 <<< "$row")" "premake"
case "$(cut -f2 <<< "$row")" in
  "ALTER TABLE \`t\`.\`rs\` REORGANIZE PARTITION pmax INTO ("*"p30"*) pass "statement is the REORGANIZE of pmax" ;;
  *) fail "statement is the REORGANIZE of pmax" "got: $(cut -f2 <<< "$row")" ;;
esac
eq "message column is NULL" "$(cut -f3 <<< "$row")" "NULL"
eq "layout unchanged" "$(parts t rs)" "p0,p10,pmax"
eq "rows logged as dry_run" "$(logs rs dry_run)" "1"

# a real run returns nothing
out=$(mysql_client -B -e "CALL partman.run_maintenance_table('t.rs', NULL, FALSE)" 2>&1)
eq "real run prints no result set" "$out" ""
eq "layout applied" "$(parts t rs)" "p0,p10,p20,p30,pmax"

# retention in the plan: CREATE TABLE LIKE, REMOVE PARTITIONING, EXCHANGE, DROP
q "CREATE TABLE t.rt (id INT NOT NULL PRIMARY KEY)"
q "CALL partman.create_parent('t.rt', 'id', 'id', '10', 1)"
q "INSERT INTO t.rt VALUES (5), (15), (25)"
q "UPDATE partman.part_config SET premake = 1, retention = '10', retention_keep_table = 1 WHERE table_name = 'rt'"
out=$(mysql_client -B -N -e "CALL partman.run_maintenance_table('t.rt', NULL, TRUE)" 2>&1)
eq "four retention steps for the expired partition" "$(awk -F'\t' '$1 == "retention"' <<< "$out" | wc -l | tr -d ' ')" "4"
steps=$(awk -F'\t' '$1 == "retention" { split($2, w, " "); printf "%s%s %s", sep, w[1], w[2]; sep = "|" }' <<< "$out")
eq "statement order" "$steps" "CREATE TABLE|ALTER TABLE|ALTER TABLE|ALTER TABLE"
eq "layout and rows untouched" "$(parts t rt):$(q "SELECT COUNT(*) FROM t.rt")" "p0,p10,pmax:3"
# a table skipped for an unfinished partition_data_proc shows in the plan
q "CREATE TABLE t.sk (id INT NOT NULL PRIMARY KEY)"
q "CALL partman.create_parent('t.sk', 'id', 'id', '10', 1)"
q "UPDATE partman.part_config SET partition_data_in_progress = 1 WHERE table_name = 'sk'"
out=$(mysql_client -B -N -e "CALL partman.run_maintenance_table('t.sk', NULL, TRUE)" 2>&1)
eq "skipped table: one row" "$(wc -l <<< "$out" | tr -d ' ')" "1"
eq "skipped table: action" "$(cut -f1 <<< "$out")" "maintenance"
case "$(cut -f3 <<< "$out")" in
  "table skipped: partition_data_proc has not finished"*) pass "skipped table: message" ;;
  *) fail "skipped table: message" "got: $(cut -f3 <<< "$out")" ;;
esac
tap_finish
