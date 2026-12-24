#!/usr/bin/env bash
# bin/throttle_on_replica_lag.sh with a stub client: --opt=value, the time limit of a client call (a hung replica
# does not stop the flag), the named connections of a MariaDB multi-source replica, and the privileges in the help.
# Needs no server. The time limit checks need timeout or gtimeout and are skipped without one.
# Usage: test-fix-shell-throttle.sh <container>   (unused)
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
SCRIPT="$ROOT/bin/throttle_on_replica_lag.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# For --host H: H.all answers SHOW ALL SLAVES STATUS (else a syntax error, as MySQL), H.out SHOW REPLICA STATUS,
# H.hang sleeps, H.lost loses the connection on ALL SLAVES, H.down refuses every connection. Without --host the statement goes to sql.log.
cat > "$WORK/stub" <<'STUB'
#!/usr/bin/env bash
host="" sql=""
while (( $# > 0 )); do
  case "$1" in
    --host=*) host="${1#--host=}" ;;
    -e) sql="$2"; shift ;;
  esac
  shift
done
if [[ -z "$host" || "$host" == src ]]; then printf '%s\n' "$sql" >> "$WORK/sql.log"; exit 0; fi
echo "$host $sql" >> "$WORK/calls.log"
if [[ -f "$WORK/$host.hang" ]]; then exec sleep 30; fi
if [[ -f "$WORK/$host.down" ]]; then echo "ERROR 2003 (HY000): Can't connect to MySQL server" >&2; exit 1; fi
case "$sql" in
  "SHOW ALL SLAVES STATUS")
    if [[ -f "$WORK/$host.lost" ]]; then echo "ERROR 2013 (HY000): Lost connection" >&2; exit 1; fi
    if [[ -f "$WORK/$host.all" ]]; then cat "$WORK/$host.all"; exit 0; fi
    echo "ERROR 1064 (42000): You have an error in your SQL syntax" >&2; exit 1 ;;
  "SHOW REPLICA STATUS") cat "$WORK/$host.out"; exit 0 ;;
esac
exit 1
STUB
chmod +x "$WORK/stub"
export WORK MYSQL="$WORK/stub"

row() { printf '             Slave_SQL_Running: %s\n         Seconds_Behind_Master: %s\n' "$1" "$2"; }
run() {
  rm -f "$WORK/sql.log" "$WORK/calls.log"
  RC=0
  OUT="$("$SCRIPT" "$@" 2>&1)" || RC=$?
  SQLS="$(cat "$WORK/sql.log" 2>/dev/null || true)"
}
has() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "have: $2" "want to contain: $3"; fi; }

tap_plan 15

row Yes 9 > "$WORK/r1.out"
run --max-lag=8 --expiry=60 --host=src --port=3306 --user=u r1
eq "--opt=value: exit 0" "$RC" 0
has "--opt=value: the values are used" "$OUT" "replica r1 lag 9 s > 8 (expires in 60 s)"
run --max-lag= r1
eq "--max-lag= exits 64" "$RC" 64

# only a named connection is stopped: SHOW REPLICA STATUS, the default connection, looks healthy
row Yes 0 > "$WORK/m.out"
{ row Yes 0; row No NULL; } > "$WORK/m.all"
run --max-lag 30 m
has "multi-source: a stopped named connection sets the flag" "$OUT" "replica m SQL thread is not running"
{ row Yes 0; row Yes 99; } > "$WORK/m.all"
run --max-lag 30 m
has "multi-source: the lag of a named connection counts" "$OUT" "replica m lag 99 s > 30"
: > "$WORK/m.lost"
run --max-lag 30 m
has "lost connection: the replica cannot be read" "$OUT" "replica m cannot be read"
eq "lost connection: the default connection is not asked alone" "$(grep -c 'SHOW REPLICA' "$WORK/calls.log")" 0

: > "$WORK/d.down"
run --max-lag 30 d
has "unreachable: the replica cannot be read" "$OUT" "replica d cannot be read"
eq "unreachable: no third connection attempt" "$(grep -c '^d ' "$WORK/calls.log")" 2

help="$("$SCRIPT" --help)"
has "help: MySQL privilege" "$help" "REPLICATION CLIENT on MySQL"
has "help: MariaDB privilege" "$help" "REPLICA MONITOR on MariaDB"

if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
  row Yes 999 > "$WORK/r1.out"
  : > "$WORK/h.hang"
  start=$SECONDS
  run --max-lag 30 --query-timeout 2 r1 h
  has "hung replica: the flag is set" "$SQLS" "throttle_on_replica_lag: replica h cannot be read"
  has "hung replica: reported" "$OUT" "replica h: no answer within 2 s"
  eq "hung replica: one statement only" "$(grep -c '^h ' "$WORK/calls.log")" 1
  eq "hung replica: the run ends in time" "$(( SECONDS - start < 20 ))" 1
else
  for i in 1 2 3 4; do skip "time limit check $i" "no timeout or gtimeout"; done
fi

tap_finish
