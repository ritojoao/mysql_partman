#!/usr/bin/env bash
# Static check, no database: the server version check is written in sql/guards.sql and in the 0.8.0--0.9.0 update
# script (a second copy of the guard); both must stay identical. sql/functions/_server_version.sql must keep the
# '5.5.5-' prefix rule that both copies apply.
# Usage: test-guard-version-sync.sh   (any argument is ignored)
source "$(dirname "$0")/../lib.sh"

ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
GUARDS="$ROOT/sql/guards.sql"
UPDATE="$ROOT/updates/mysql_partman--0.8.0--0.9.0.sql"
SERVER_VERSION="$ROOT/sql/functions/_server_version.sql"
MSG='requires MySQL 8.0+ or MariaDB 10.11+'

# version_lines FILE: from "SET v_ver = VERSION();" through the SIGNAL with the version message,
# without comment lines, CR removed, whitespace squeezed.
version_lines() {
  tr -d '\r' < "$1" \
    | sed -n "/SET v_ver = VERSION();/,/$MSG/p" \
    | grep -vE '^[[:space:]]*--' \
    | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]+/ /g'
}

# mode_lines FILE: from the sql_mode condition through the SIGNAL with the sql_mode message, same cleanup.
mode_lines() {
  tr -d '\r' < "$1" \
    | sed -n "/@@SESSION.sql_mode LIKE/,/install needs a sql_mode without ORACLE/p" \
    | grep -vE '^[[:space:]]*--' \
    | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]+/ /g'
}

tap_plan 7

G="$(version_lines "$GUARDS")"
U="$(version_lines "$UPDATE")"
GM="$(mode_lines "$GUARDS")"
UM="$(mode_lines "$UPDATE")"

if [[ "$G" == *"$MSG"* && "$G" == *"SUBSTRING_INDEX"* ]]; then pass "sql/guards.sql: version check found"
else fail "sql/guards.sql: version check found" "extracted text: $G"; fi

if [[ "$U" == *"$MSG"* && "$U" == *"SUBSTRING_INDEX"* ]]; then pass "update script: version check found"
else fail "update script: version check found" "extracted text: $U"; fi

if [[ "$G" == "$U" ]]; then pass "guards.sql and the 0.8.0--0.9.0 update script have the same version check"
else fail "guards.sql and the 0.8.0--0.9.0 update script have the same version check" "$(diff <(echo "$G") <(echo "$U"))"; fi

if grep -qF "'5.5.5-%'" "$GUARDS" && grep -qF "'5.5.5-%'" "$UPDATE" && grep -qF "'^5[.]5[.]5-'" "$SERVER_VERSION"; then
  pass "all three parsers strip the 5.5.5- prefix"
else fail "all three parsers strip the 5.5.5- prefix" "check '5.5.5-%' in guards.sql and the update script, '^5[.]5[.]5-' in _server_version.sql"; fi

if grep -qF "$MSG" "$GUARDS" && grep -qF "$MSG" "$UPDATE" && grep -qF "SUBSTRING_INDEX" "$GUARDS" \
   && grep -q "5.5.5-" "$SERVER_VERSION"; then
  pass "the version message is in both guard copies and _server_version.sql names the 5.5.5- rule"
else fail "the version message is in both guard copies and _server_version.sql names the 5.5.5- rule"; fi

if [[ "$GM" == *ORACLE* && "$GM" == *NO_BACKSLASH_ESCAPES* && "$UM" == *ORACLE* && "$UM" == *NO_BACKSLASH_ESCAPES* ]]; then
  pass "both guard copies refuse ORACLE and NO_BACKSLASH_ESCAPES"
else fail "both guard copies refuse ORACLE and NO_BACKSLASH_ESCAPES" "guards: $GM / update: $UM"; fi

if [[ -n "$GM" && "$GM" == "$UM" ]]; then pass "guards.sql and the 0.8.0--0.9.0 update script have the same sql_mode check"
else fail "guards.sql and the 0.8.0--0.9.0 update script have the same sql_mode check" "$(diff <(echo "$GM") <(echo "$UM"))"; fi

tap_finish
