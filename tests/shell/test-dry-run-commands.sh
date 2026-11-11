#!/usr/bin/env bash
# create_partition with dry_run: the gh_ost, pt_osc and spirit columns of the real result set are single-quoted for
# a POSIX shell. Plain names, a round trip through the shell parser with a quote and a space in the names,
# and a comma in the table name (no pt_osc line, a note).
# Usage: test-dry-run-commands.sh <container>   (PW in the environment)
C="${1:?usage: test-dry-run-commands.sh <container>}"
source "$(dirname "$0")/../lib.sh"

cleanup() {
  q "DROP DATABASE IF EXISTS tdc2; DROP DATABASE IF EXISTS \`o'q\`; DELETE FROM partman.part_config WHERE table_schema IN ('tdc2', 'o''q')" >/dev/null 2>&1
}
trap cleanup EXIT
cleanup

# raw_row SQL: the first row, columns separated by a tab, without the client's escaping of backslash and newline.
raw_row() { mysql_client --raw --batch --skip-column-names -e "$1" 2>&1; }

tap_plan 18
q "CREATE DATABASE tdc2; CREATE DATABASE \`o'q\`"
q "CREATE TABLE tdc2.t (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"
q "CREATE TABLE \`o'q\`.\`t 1\` (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"
q "CREATE TABLE tdc2.\`a,b\` (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"

dry() {  # dry SCHEMA_TABLE_SQL_LITERAL
  raw_row "SET timestamp = UNIX_TIMESTAMP('2026-11-10 12:00:00'); CALL partman.create_partition($1, 'created_at', '1 day', '{\"premake\": 2, \"dry_run\": true}')"
}

# --- 1. plain names ------------------------------------------------------------------------------
row=$(dry "'tdc2.t'")
IFS=$'\t' read -r alter_sql clause gh pt sp note <<<"$row"
rep="'\\''"
want_clause="${clause//\'/$rep}"
eq "gh_ost line for plain names" "$gh" "gh-ost --database='tdc2' --table='t' --alter='${want_clause}' --execute"
eq "pt_osc line for plain names" "$pt" "pt-online-schema-change --alter '${want_clause}' 'D=tdc2,t=t' --execute"
sp_want="spirit --host='<host:port>' --username='<user>' --password='<password>' --database='tdc2' --table='t' --alter='${want_clause}'"
is_mariadb && sp_want="NULL"
eq "spirit line for plain names (NULL on MariaDB)" "$sp" "$sp_want"
eq "no note for plain names" "$note" "NULL"

# --- 2. round trip through the shell parser -------------------------------------------------------
row=$(dry "'\`o''q\`.\`t 1\`'")
IFS=$'\t' read -r alter_sql clause gh pt sp note <<<"$row"
[[ -n "$gh" && "$gh" != ERROR* ]] || fail "dry run on o'q.t 1" "$row"
parsed=$(eval "set -- $gh; printf '%s\n' \"\$#\" \"\$1\" \"\$2\" \"\$3\" \"\$4\" \"\$5\"")
mapfile -t g <<<"$parsed"
eq "gh_ost: five words" "${g[0]}" "5"
eq "gh_ost: command and --execute" "${g[1]} ${g[5]}" "gh-ost --execute"
eq "gh_ost: database with a quote" "${g[2]}" "--database=o'q"
eq "gh_ost: table with a space" "${g[3]}" "--table=t 1"
eq "gh_ost: alter is the clause" "${g[4]}" "--alter=${clause}"
parsed=$(eval "set -- $pt; printf '%s\n' \"\$#\" \"\$1\" \"\$2\" \"\$3\" \"\$4\" \"\$5\"")
mapfile -t p <<<"$parsed"
eq "pt_osc: five words" "${p[0]}" "5"
eq "pt_osc: command, --alter and --execute" "${p[1]} ${p[2]} ${p[5]}" "pt-online-schema-change --alter --execute"
eq "pt_osc: alter is the clause" "${p[3]}" "$clause"
eq "pt_osc: DSN with a quote and a space" "${p[4]}" "D=o'q,t=t 1"

parsed=$(eval "set -- ${sp//NULL/x}; printf '%s\n' \"\$#\" \"\$5\" \"\$6\" \"\$7\"")
mapfile -t s <<<"$parsed"
eq_mysql "spirit: seven words" "${s[0]}" "7" "spirit needs MySQL 8.0+"
eq_mysql "spirit: database and table" "${s[1]} ${s[2]}" "--database=o'q --table=t 1" "spirit needs MySQL 8.0+"
eq_mysql "spirit: alter is the clause" "${s[3]}" "--alter=${clause}" "spirit needs MySQL 8.0+"

# --- 3. comma in the table name -------------------------------------------------------------------
row=$(dry "'tdc2.\`a,b\`'")
IFS=$'\t' read -r alter_sql clause gh pt sp note <<<"$row"
eq "comma in a table name: pt_osc is NULL" "$pt" "NULL"
[[ "$note" == *comma* ]] && pass "comma in a table name: note mentions the comma" || fail "comma in a table name: note mentions the comma" "note: $note"

tap_finish
