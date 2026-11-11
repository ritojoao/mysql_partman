#!/usr/bin/env bash
# maintenance_event_definition returns a CREATE EVENT statement: the client runs the text it returns and the
# event shows up in information_schema.EVENTS with the name, schedule, status and definer asked for. One schema
# name needs quoting (a quote and a backtick). Running the text twice is harmless (IF NOT EXISTS). The events
# this test creates are dropped at the end, also on failure.
# Usage: test-maintenance-event-definition.sh <container>   (PW in the environment)
C="${1:?usage: test-maintenance-event-definition.sh <container>}"
source "$(dirname "$0")/../lib.sh"

cleanup() {
  q "DROP EVENT IF EXISTS partman.\`run_maintenance_tmed\`; DROP EVENT IF EXISTS partman.\`run_maintenance_o'q\`\`b\`; DROP EVENT IF EXISTS partman.\`tmed_off\`" >/dev/null 2>&1
}
trap cleanup EXIT
cleanup

# raw_row SQL: the first row without the client's escaping of backslash and newline.
raw_row() { mysql_client --raw --batch --skip-column-names -e "$1" 2>&1; }

# ev_field NAME COLUMN: one column of the event partman.NAME ('' when there is none).
ev_field() {
  local name="${1//"'"/"''"}"
  q "SELECT $2 FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman' AND EVENT_NAME = '$name'"
}

tap_plan 18

# --- 1. a plain schema, every 30 minutes ---------------------------------------------------------
stmt=$(raw_row "CALL partman.maintenance_event_definition('{\"schema\": \"tmed\", \"every\": \"30 MINUTE\"}')")
[[ "$stmt" == "CREATE EVENT IF NOT EXISTS "* ]] && pass "the procedure returns a CREATE EVENT statement" || fail "the procedure returns a CREATE EVENT statement" "$stmt"
eq "the procedure itself created nothing" "$(ev_field run_maintenance_tmed "COUNT(*)")" "0"
if out=$(printf '%s\n' "$stmt" | mysql_client 2>&1); then pass "the statement runs"; else fail "the statement runs" "$out"; fi
eq "event exists in schema partman" "$(ev_field run_maintenance_tmed EVENT_NAME)" "run_maintenance_tmed"
eq "interval is 30 MINUTE" "$(ev_field run_maintenance_tmed "CONCAT(INTERVAL_VALUE, ' ', INTERVAL_FIELD)")" "30 MINUTE"
eq "status is ENABLED" "$(ev_field run_maintenance_tmed STATUS)" "ENABLED"
eq "on completion preserve" "$(ev_field run_maintenance_tmed ON_COMPLETION)" "PRESERVE"
eq "the body calls the schema entry point" "$(ev_field run_maintenance_tmed EVENT_DEFINITION)" "CALL partman.run_maintenance_schema('tmed')"
if out=$(printf '%s\n' "$stmt" | mysql_client 2>&1); then pass "running the statement again succeeds (IF NOT EXISTS)"; else fail "running the statement again succeeds (IF NOT EXISTS)" "$out"; fi

# --- 2. a schema name with a quote and a backtick ------------------------------------------------
stmt=$(raw_row "CALL partman.maintenance_event_definition('{\"schema\": \"o''q\`b\"}')")
if out=$(printf '%s\n' "$stmt" | mysql_client 2>&1); then pass "the statement for o'q\`b runs"; else fail "the statement for o'q\`b runs" "$stmt" "$out"; fi
eq "event name keeps the quote and the backtick" "$(ev_field "run_maintenance_o'q\`b" EVENT_NAME)" "run_maintenance_o'q\`b"
# information_schema.EVENTS shows string literals of the body unescaped, so read SHOW CREATE EVENT instead.
out=$(q "SHOW CREATE EVENT partman.\`run_maintenance_o'q\`\`b\`" 2>&1)
if [[ "$out" == *"CALL partman.run_maintenance_schema('o''q\`b')"* ]]; then pass "the body holds the schema name as a literal"; else fail "the body holds the schema name as a literal" "$out"; fi
eq "default interval is 1 HOUR" "$(ev_field "run_maintenance_o'q\`b" "CONCAT(INTERVAL_VALUE, ' ', INTERVAL_FIELD)")" "1 HOUR"

# --- 3. definer, own name, disabled --------------------------------------------------------------
stmt=$(raw_row "CALL partman.maintenance_event_definition('{\"schema\": \"tmed\", \"name\": \"tmed_off\", \"definer\": \"root@localhost\", \"enabled\": false}')")
if out=$(printf '%s\n' "$stmt" | mysql_client 2>&1); then pass "the statement with DEFINER and DISABLE runs"; else fail "the statement with DEFINER and DISABLE runs" "$stmt" "$out"; fi
eq "own event name" "$(ev_field tmed_off EVENT_NAME)" "tmed_off"
eq "definer is root@localhost" "$(ev_field tmed_off DEFINER)" "root@localhost"
eq "status is DISABLED" "$(ev_field tmed_off STATUS)" "DISABLED"

# --- 4. the cleanup removes what the test created -------------------------------------------------
cleanup
eq "no event of this test is left" "$(q "SELECT COUNT(*) FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman' AND EVENT_NAME NOT IN ('run_maintenance_event', 'partition_data_async_event')")" "0"

tap_finish
