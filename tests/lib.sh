# shellcheck shell=bash
# Helpers for tests/run.sh, tests/run-local.sh and tests/shell/test-*.sh.
# Expects $PW, and either $C (container name: docker exec) or $MPM_HOST, $MPM_PORT, $MPM_USER
# (an existing server reached with the local mysql client; set by run-local.sh).
# Shell tests print TAP lines: call tap_plan N first and tap_finish last.

MPM_TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# mysql_client ARGS...: the mysql command line for the current target.
mysql_client() {
  if [[ -n "${MPM_HOST:-}" ]]; then
    MYSQL_PWD="${PW:-}" "${MPM_CLIENT:-mysql}" -h"$MPM_HOST" -P"${MPM_PORT:-3306}" -u"${MPM_USER:-root}" "$@"
  else
    docker exec -i -e MYSQL_PWD="$PW" "$C" "${MPM_CLIENT:-mysql}" -uroot -h127.0.0.1 "$@"
  fi
}

sql() { mysql_client -N -B "$@"; }
q() { sql -e "$1"; }

# pick_tests: set TESTS_GLOB and SHELL_GLOB from MPM_TESTS and MPM_SHELL.
pick_tests() {
  TESTS_GLOB="${MPM_TESTS:-tests/test-*.sql}"
  if [[ -n "${MPM_SHELL:-}" ]]; then SHELL_GLOB="$MPM_SHELL"
  elif [[ -n "${MPM_TESTS:-}" ]]; then SHELL_GLOB=""
  else SHELL_GLOB="tests/shell/test-*.sh"; fi
}

# mysql_file FILE: run a SQL file as TAP output (stdout and stderr together).
mysql_file() {
  mysql_client --batch --raw --skip-column-names --force < "$1" 2>&1
}

# check_output NAME OUTPUT: update PASS, FAIL, FILES; print failing lines and a one-line result.
check_output() {
  local name="$1" out="$2" ok nok plan problems=0 bad
  ok=$(grep -c '^ok [0-9]' <<< "$out")
  nok=$(grep -c '^not ok [0-9]' <<< "$out")
  plan=$(grep '^1\.\.[0-9][0-9]*$' <<< "$out" | tail -n 1)
  plan="${plan#1..}"
  bad=$(grep -E '^(not ok |ERROR|# Looks like|# have:|# want:)' <<< "$out")
  FILES=$((FILES + 1))
  PASS=$((PASS + ok))
  FAIL=$((FAIL + nok))
  if [[ -z "$plan" ]]; then
    echo "   $name: no plan line (1..N)"; problems=$((problems + 1))
  elif (( plan != ok + nok )); then
    echo "   $name: plan 1..$plan but $((ok + nok)) assertion lines"; problems=$((problems + 1))
  fi
  if grep -q '^ERROR' <<< "$out"; then problems=$((problems + 1)); fi
  if grep -q '^# Looks like you planned' <<< "$out"; then problems=$((problems + 1)); fi
  FAIL=$((FAIL + problems))
  if (( nok > 0 || problems > 0 )); then
    echo "   FAIL $name: $ok ok, $nok not ok"
    [[ -n "$bad" ]] && sed 's/^/        /' <<< "$bad"
  else
    echo "   ok   $name: $ok ok"
  fi
}

# run_test_file FILE: reset schemas t, t_archive and the partman tables, run FILE (.sql through the
# client, anything else with bash), and check its TAP output. Updates PASS, FAIL, FILES.
run_test_file() {
  local f="$1" out
  if ! out=$(sql < "$MPM_TESTS_DIR/tap/reset.sql" 2>&1); then
    echo "   reset failed before $f: $out"; FAIL=$((FAIL + 1)); return 0
  fi
  if [[ "$f" == *.sql ]]; then
    out=$(mysql_file "$f")
  else
    out=$(bash "$f" "${C:-local}" 2>&1)
  fi
  check_output "$(basename "$f")" "$out"
}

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

# skip desc reason: a passing result for something that cannot apply on this server.
skip() { TAP_N=$((TAP_N + 1)); echo "ok $TAP_N - $1 # SKIP $2"; }

# is_mariadb: true when the server under test is MariaDB (asks the server, so it also holds under run-local.sh).
is_mariadb() {
  if [[ -z "${MPM_IS_MARIADB:-}" ]]; then MPM_IS_MARIADB="$(q "SELECT VERSION() LIKE '%MariaDB%'")"; fi
  [[ "$MPM_IS_MARIADB" == 1 ]]
}

# eq_mysql desc have want reason: eq on MySQL; on MariaDB a passing "# SKIP mariadb: reason" result.
eq_mysql() {
  if is_mariadb; then skip "$1" "mariadb: $4"; else eq "$1" "$2" "$3"; fi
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
