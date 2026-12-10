#!/usr/bin/env bash
# bin/throttle_on_replica_lag.sh against a stub client (the script takes the client from $MYSQL): the lag rules, the
# ownership rule of the flag (only a reason starting with 'throttle_on_replica_lag: ' is cleared or overwritten), the statements sent
# to the source, the client error printed for an unreadable replica, and the option files. Needs no server.
# Usage: test-throttle-script.sh <container>   (unused)
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
SCRIPT="$ROOT/bin/throttle_on_replica_lag.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The stub client: logs its arguments to $WORK/args.log and every statement sent to the source (no --host) to
# $WORK/sql.log. For a replica (--host H) it prints $WORK/H.out for SHOW REPLICA STATUS, $WORK/H.slave for SHOW SLAVE
# STATUS, and fails with the text of $WORK/H.err when that file exists or when there is no output file.
cat > "$WORK/stub" <<'STUB'
#!/usr/bin/env bash
host="" sql="" all="$*"
while (( $# > 0 )); do
  case "$1" in
    --host=*) host="${1#--host=}" ;;
    -e) sql="$2"; shift ;;
  esac
  shift
done
echo "$all" >> "$WORK/args.log"
if [[ -z "$host" ]]; then printf '%s\n' "$sql" >> "$WORK/sql.log"; exit 0; fi
if [[ -f "$WORK/$host.err" ]]; then cat "$WORK/$host.err" >&2; exit 1; fi
case "$sql" in
  "SHOW REPLICA STATUS"*) if [[ -f "$WORK/$host.out" ]]; then cat "$WORK/$host.out"; exit 0; fi
                          echo "ERROR 1064 (42000): You have an error in your SQL syntax" >&2; exit 1 ;;
  "SHOW SLAVE STATUS"*) if [[ -f "$WORK/$host.slave" ]]; then cat "$WORK/$host.slave"; exit 0; fi ;;
esac
echo "ERROR 2003: no such host $host" >&2; exit 1
STUB
chmod +x "$WORK/stub"
export WORK MYSQL="$WORK/stub"

# channel RUNNING LAG: one SHOW REPLICA STATUS \G row
channel() {
  printf '*************************** 1. row ***************************\n'
  printf '             Replica_IO_Running: Yes\n            Replica_SQL_Running: %s\n        Seconds_Behind_Source: %s\n' "$1" "$2"
}

# run ARGS...: run the script, keep stdout in $OUT, stderr in $ERR, the status in $RC and the statements in $SQLS.
run() {
  rm -f "$WORK/sql.log" "$WORK/args.log"
  RC=0
  OUT="$("$SCRIPT" "$@" 2>"$WORK/stderr")" || RC=$?
  ERR="$(cat "$WORK/stderr")"
  SQLS="$(cat "$WORK/sql.log" 2>/dev/null || true)"
}

has() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "have: $2" "want to contain: $3"; fi; }
hasnt() { if grep -qF -- "$3" <<< "$2"; then fail "$1" "have: $2" "want not to contain: $3"; else pass "$1"; fi; }

tap_plan 26

# clean run: only a flag of the watcher is deleted, in one statement
channel Yes 5 > "$WORK/r1.out"
run --max-lag 30 r1
eq "clean run: exit 0" "$RC" "0"
has "clean run: reports off" "$OUT" "throttle off"
has "clean run: one DELETE guarded by the prefix" "$SQLS" "DELETE FROM partman.part_throttle WHERE id = 1 AND LEFT(reason, 25) = 'throttle_on_replica_lag: '"
hasnt "clean run: throttle_clear is not called" "$SQLS" "throttle_clear"

# lag over the limit: one INSERT that overwrites only the watcher's own (or an expired) row
channel Yes 99 > "$WORK/r1.out"
run --max-lag 30 --expiry 90 r1
has "lag: reports the reason" "$OUT" "throttle on: replica r1 lag 99 s > 30 (expires in 90 s)"
has "lag: the reason is in the statement" "$SQLS" "VALUES (1, 'throttle_on_replica_lag: replica r1 lag 99 s > 30'"
has "lag: the expiry is in the statement" "$SQLS" "INTERVAL 90 SECOND"
has "lag: the row is overwritten only when owned" "$SQLS" "reason = IF((LEFT(reason, 25) = 'throttle_on_replica_lag: ' OR (expires_at IS NOT NULL AND expires_at <= UTC_TIMESTAMP())), VALUES(reason), reason)"

# several channels: the largest lag counts, a stopped or NULL channel counts as lagging
{ channel Yes 5; channel Yes 99; } > "$WORK/r1.out"
run --max-lag 30 r1
has "channels: the largest lag counts" "$OUT" "replica r1 lag 99 s > 30"
{ channel Yes 5; channel No 0; } > "$WORK/r1.out"
run --max-lag 30 r1
has "channels: a stopped SQL thread counts as lagging" "$OUT" "replica r1 SQL thread is not running"
{ channel Yes 5; channel Yes NULL; } > "$WORK/r1.out"
run --max-lag 30 r1
has "channels: a NULL lag counts as lagging" "$OUT" "replica r1 lag unknown"

# the lag text never reaches the SQL unless it is digits
channel Yes "1'); DROP DATABASE partman; --" > "$WORK/r1.out"
run --max-lag 30 r1
has "odd lag: treated as unknown" "$OUT" "replica r1 lag unknown"
hasnt "odd lag: nothing of it in the SQL" "$SQLS" "DROP"

# a replica that cannot be read: the client error is kept and the flag is set
echo "ERROR 2003 (HY000): Can't connect to MySQL server on 'r2'" > "$WORK/r2.err"
run --max-lag 30 r2
has "unreadable: the flag is set" "$OUT" "throttle on: replica r2 cannot be read"
has "unreadable: the client error goes to stderr" "$ERR" "Can't connect to MySQL server on 'r2'"
has "unreadable: the statement was sent" "$SQLS" "throttle_on_replica_lag: replica r2 cannot be read"

# SHOW SLAVE STATUS when the server does not know SHOW REPLICA STATUS
rm -f "$WORK/r3.out"
printf '*************************** 1. row ***************************\n        Slave_SQL_Running: Yes\n    Seconds_Behind_Master: 7\n' > "$WORK/r3.slave"
run --max-lag 30 r3
has "old server: SHOW SLAVE STATUS is used" "$OUT" "throttle off: worst lag 7 s <= 30"

# an empty status is not a replica
: > "$WORK/r4.out"
run --max-lag 30 r4
has "not a replica: the flag is set" "$OUT" "replica r4 is not a replica"

# dry run sends nothing to the source; the option files go first on the client line
channel Yes 99 > "$WORK/r1.out"
run --dry-run --max-lag 30 r1
eq "dry run: nothing sent to the source" "$SQLS" ""
run --max-lag 30 --defaults-extra-file=/etc/partman/throttle.cnf --user w r1
eq "option file: --defaults-extra-file is the first client argument" "$(head -n 1 "$WORK/args.log" | cut -d' ' -f1)" "--defaults-extra-file=/etc/partman/throttle.cnf"

# a leading zero is decimal, never octal; a missing option value is a usage error
channel Yes 9 > "$WORK/r1.out"
run --max-lag 08 r1
has "leading zero: 08 is 8, so lag 9 sets the flag" "$OUT" "throttle on: replica r1 lag 9 s > 8"
run --max-lag 010 r1
has "leading zero: 010 is 10, so lag 9 clears the flag" "$OUT" "throttle off: worst lag 9 s <= 10"
run --max-lag
eq "missing value: --max-lag alone exits 64" "$RC" "64"
# an empty value is treated like a missing one: exit 64 and a usage message, for every option that takes a value
bad="" badmsg=""
for opt in --max-lag --expiry --host --port --user --defaults-file --defaults-extra-file; do
  run --max-lag 8 "$opt" "" r1
  (( RC == 64 )) || bad="$bad $opt(exit $RC)"
  [[ "$ERR" == *"$opt needs a value"* ]] || badmsg="$badmsg $opt"
done
if [[ -z "$bad" ]]; then pass "an empty option value exits 64"; else fail "an empty option value exits 64" "bad:$bad"; fi
if [[ -z "$badmsg" ]]; then pass "an empty option value is reported as a usage error"; else fail "an empty option value is reported as a usage error" "bad:$badmsg" "last stderr: $ERR"; fi
run --max-lag 8 --expiry 08 r1
has "leading zero: --expiry 08 is accepted as 8" "$OUT" "(expires in 8 s)"

tap_finish
