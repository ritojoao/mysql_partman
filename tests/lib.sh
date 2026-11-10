# Helpers for tests/run.sh and tests/shell/test-*.sh. Expects $C (container) and $PW.
# Shell tests print TAP lines: call tap_plan N first and tap_finish last.

sql() { docker exec -i -e MYSQL_PWD="$PW" "$C" mysql -uroot -h127.0.0.1 -N -B "$@"; }
q() { sql -e "$1"; }

TAP_N=0 TAP_PLAN=0 TAP_FAILED=0
tap_plan() { TAP_PLAN=$1; TAP_N=0; TAP_FAILED=0; }
pass() { TAP_N=$((TAP_N + 1)); echo "ok $TAP_N - $1"; }
fail() {
  TAP_N=$((TAP_N + 1)); TAP_FAILED=$((TAP_FAILED + 1)); echo "not ok $TAP_N - $1"; shift
  for line in "$@"; do echo "# $line"; done
}
tap_finish() {
  echo "1..$TAP_N"
  (( TAP_N == TAP_PLAN )) || echo "# Looks like you planned $TAP_PLAN tests but ran $TAP_N"
  (( TAP_FAILED == 0 )) || echo "# Looks like you failed $TAP_FAILED of $TAP_N"
}

# eq desc have want
eq() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "have: $2" "want: $3"; fi
}

# do_sql desc SQL: statement that must succeed.
do_sql() {
  local out
  if out=$(q "$2" 2>&1); then pass "$1"; else fail "$1" "$out"; fi
}

# parts schema table: partition names in order, comma separated.
parts() {
  q "SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR ',')
       FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = '$1' AND TABLE_NAME = '$2'"
}

# logs table status: number of part_log rows.
logs() {
  q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = '$1' AND status = '$2'"
}
