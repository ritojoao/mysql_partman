# Helpers for tests/cases.sh. Expects $C (container) and $PW.

sql() { docker exec -i -e MYSQL_PWD="$PW" "$C" mysql -uroot -h127.0.0.1 -N -B "$@"; }
q() { sql -e "$1"; }

# at '2026-11-10 12:00:00' 'SQL': run SQL with NOW() pinned to that instant.
at() { q "SET timestamp = UNIX_TIMESTAMP('$1'); $2"; }

pass() { PASS=$((PASS + 1)); echo "   ok   $1"; }
fail() { FAIL=$((FAIL + 1)); echo "   FAIL $1"; shift; for line in "$@"; do echo "        $line"; done; }

# do_sql desc SQL: setup step that must succeed.
do_sql() {
  local out
  if out=$(q "$2" 2>&1); then pass "$1"; else fail "$1" "$out"; fi
}
do_at() {
  local out
  if out=$(at "$2" "$3" 2>&1); then pass "$1"; else fail "$1" "$out"; fi
}

eq() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "got:  $2" "want: $3"; fi
}

# raises desc pattern SQL: SQL must fail with an error matching pattern.
raises() {
  local out
  if out=$(q "$3" 2>&1); then
    fail "$1" "expected an error, statement succeeded"
  elif grep -qi -- "$2" <<< "$out"; then
    pass "$1"
  else
    fail "$1" "error did not match '$2': $out"
  fi
}

# parts schema table: partition names in order.
parts() {
  q "SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR ' ')
       FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = '$1' AND TABLE_NAME = '$2'"
}

# bound schema table partition: upper bound without quotes.
bound() {
  q "SELECT TRIM(BOTH '''' FROM PARTITION_DESCRIPTION) FROM information_schema.PARTITIONS
      WHERE TABLE_SCHEMA = '$1' AND TABLE_NAME = '$2' AND PARTITION_NAME = '$3'"
}

# logs table status: number of part_log rows.
logs() {
  q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = '$1' AND status = '$2'"
}
