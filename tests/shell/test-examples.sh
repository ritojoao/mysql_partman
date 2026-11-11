#!/usr/bin/env bash
# Every script under examples/ runs to the end without an error and leaves nothing behind.
# Usage: test-examples.sh <container>   (PW in the environment)
C="${1:?usage: test-examples.sh <container>}"
source "$(dirname "$0")/../lib.sh"

EXAMPLES=("$MPM_TESTS_DIR"/../examples/[0-9]*.sql)
tap_plan $(( ${#EXAMPLES[@]} + 3 ))
eq "five example scripts" "${#EXAMPLES[@]}" "5"
for f in "${EXAMPLES[@]}"; do
  # No --force: the client stops at the first failing statement.
  if out=$(mysql_client --batch < "$f" 2>&1); then pass "$(basename "$f")"; else fail "$(basename "$f")" "$(tail -n 3 <<< "$out")"; fi
done
eq "example schemas are dropped" \
   "$(q "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME LIKE 'partman\_example\_%'")" "0"
eq "no config rows left" \
   "$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_schema LIKE 'partman\_example\_%'")" "0"
tap_finish
