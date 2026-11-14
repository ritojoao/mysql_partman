# shellcheck shell=bash
# Helpers for tests/shell/test-crash-*.sh: a server of its own that the test kills with SIGKILL and starts again on the
# same data directory. Not a test (the name does not match test-*.sh). Source it after tests/lib.sh.
#   crash_boot SUITE_CONTAINER NAME   start <suite>-crash-<NAME> on the image of the suite container, install the
#                                     product, create schemas t and t_archive; sets C to the new container
#   crash_kill                        docker kill -s KILL (the server gets no chance to clean up)
#   crash_restart                     start the same container (same volume) and wait until it answers
#   crash_sleep_until COND [N]        poll a shell condition every 0.1 s, up to N times (default 300)
# The EXIT trap removes the container, its volume and the temporary directory.

CRASH_ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"

crash_cleanup() {
  [[ -n "${CRASH_C:-}" ]] && docker rm -fv "$CRASH_C" >/dev/null 2>&1
  [[ -n "${CRASH_VOL:-}" ]] && docker volume rm -f "$CRASH_VOL" >/dev/null 2>&1
  [[ -n "${WORK:-}" ]] && rm -rf "$WORK"
  return 0
}

crash_wait_up() {
  local i
  for i in $(seq 1 180); do
    q "SELECT 1" >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

crash_boot() {
  local suite="$1" name="$2" image
  image="$(docker inspect -f '{{.Config.Image}}' "$suite")" || return 1
  CRASH_C="${suite}-crash-${name}"
  CRASH_VOL="${CRASH_C}-data"
  WORK="$(mktemp -d)"
  trap crash_cleanup EXIT
  docker rm -fv "$CRASH_C" >/dev/null 2>&1
  docker volume rm -f "$CRASH_VOL" >/dev/null 2>&1
  local env_args srv_args
  case "$image" in
    mariadb*|*/mariadb*)
      env_args=(-e MARIADB_ROOT_PASSWORD="$PW"); srv_args=(--event-scheduler=ON) ;;
    *)
      env_args=(-e MYSQL_ROOT_PASSWORD="$PW"); srv_args=() ;;
  esac
  docker run -d --name "$CRASH_C" --memory 700m -v "${CRASH_VOL}:/var/lib/mysql" "${env_args[@]}" "$image" \
    --innodb-buffer-pool-size=64M --performance-schema=ON ${srv_args[@]+"${srv_args[@]}"} >/dev/null || return 1
  C="$CRASH_C"
  crash_wait_up || return 1
  # the image entrypoint restarts the server once after its init; make sure the real one is up and stays up
  sleep 2
  crash_wait_up || return 1
  sql < "$("$CRASH_ROOT/build.sh")" >/dev/null 2>&1 || return 1
  q "CREATE DATABASE t; CREATE DATABASE t_archive" >/dev/null 2>&1 || return 1
  return 0
}

crash_kill() { docker kill -s KILL "$CRASH_C" >/dev/null 2>&1; }

crash_restart() {
  docker start "$CRASH_C" >/dev/null 2>&1 || return 1
  crash_wait_up
}

crash_sleep_until() {
  local cond="$1" n="${2:-300}" i
  for ((i = 0; i < n; i++)); do
    eval "$cond" && return 0
    sleep 0.1
  done
  return 1
}

# crash_seq N: a derived table "seq" with column n = 0..N-1 (N up to 1,000,000), for INSERT ... SELECT ... FROM $(crash_seq N)
crash_seq() {
  local n="$1" digits=1 lim=10 i sel="" dig="(SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9)"
  while (( lim < n )); do digits=$((digits + 1)); lim=$((lim * 10)); done
  local expr="" from="" mul=1
  for ((i = 0; i < digits; i++)); do
    expr+="${expr:+ + }d$i.N * $mul"; from+="${from:+, }$dig d$i"; mul=$((mul * 10))
  done
  echo "(SELECT $expr AS n FROM $from LIMIT $n) seq"
}

# crash_contiguous SCHEMA TABLE: 1 when the daily partitions pYYYYMMDD (pmax left out) follow each other with no gap
crash_contiguous() {
  q "SELECT COUNT(*) > 0 AND COUNT(*) = DATEDIFF(STR_TO_DATE(MAX(SUBSTR(PARTITION_NAME, 2)), '%Y%m%d'), STR_TO_DATE(MIN(SUBSTR(PARTITION_NAME, 2)), '%Y%m%d')) + 1
       FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = '$1' AND TABLE_NAME = '$2' AND PARTITION_NAME REGEXP '^p[0-9]{8}\$'"
}

# crash_sum TABLE...: count and CRC32 sum of (id, created_at, v) over one or more tables, as "count/sum"
crash_sum() {
  local t sel="" u=""
  for t in "$@"; do sel+="${u}SELECT id, created_at, v FROM $t"; u=" UNION ALL "; done
  q "SELECT CONCAT(COUNT(*), '/', COALESCE(SUM(CRC32(CONCAT_WS('|', id, created_at, v))), 0)) FROM ($sel) x"
}
