#!/usr/bin/env bash
# throttle_on_replica_lag.sh: an example watcher for cron. It reads the lag of the async replicas and turns the
# external throttle flag of the source on or off, so that partition_data_proc and undo_partition_proc pause while a
# replica is behind (the max_lag idea of gh-ost and pt-online-schema-change, with the flag kept on the source because
# a source cannot read the lag of its async replicas in SQL).
#
#   throttle_on_replica_lag.sh [options] --max-lag SECONDS REPLICA_HOST...
#
# For each replica it runs SHOW REPLICA STATUS (Seconds_Behind_Source) and, when the server does not know that
# statement, SHOW SLAVE STATUS (Seconds_Behind_Master): MariaDB before 10.5.1 and MySQL before 8.0.22. When the worst
# lag is over --max-lag, or a replica's SQL thread is stopped, its lag is NULL, it is not a replica or it cannot be
# reached, it calls partman.throttle_set('replica <host> lag <n> s > <max>', <expiry>) on the source; otherwise it
# calls partman.throttle_clear(). The flag expires by itself after --expiry seconds, so when this script stops
# running (cron died, host down) the moves resume after that time instead of staying blocked.
# Run it every minute or so, with --expiry at least twice the interval.
#
#   --max-lag SECONDS      lag above which the flag is set (required, 0 or more)
#   --expiry SECONDS       seconds the flag lasts when set (default 120, 1 to 31536000)
#   --host HOST            the source (default: the local server, through the client defaults)
#   --port N, --user USER  connection, used for the source and for every replica
#   --defaults-file FILE   mysql option file with the credentials ([client]); read first
#   --dry-run              print what would be done, change nothing
#   -h, --help             this text
#
# The same account must work on the source (EXECUTE on partman) and on the replicas (REPLICATION CLIENT, or
# REPLICATION SLAVE ADMIN on MySQL 8). Never a password on the command line: use --defaults-file (mode 600) or the
# MYSQL_PWD environment variable. The client binary is $MYSQL (default mysql).
# Exit codes: 0 done, 1 error, 64 usage.
#
# Example crontab line:
#   * * * * *  MYSQL_PWD=... /opt/mysql_partman/bin/throttle_on_replica_lag.sh --host src.example.com --user partman_watch --max-lag 30 replica1.example.com replica2.example.com
set -euo pipefail

PROG=throttle_on_replica_lag
MYSQL_BIN="${MYSQL:-mysql}"

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed -E 's/^# ?//'; }
die() { echo "$PROG: $*" >&2; exit 1; }
bad_usage() { echo "$PROG: $*" >&2; echo "try: $PROG --help" >&2; exit 64; }

SRC_HOST=""
CONN=()
MAX_LAG=""
EXPIRY=120
DRY=0
REPLICAS=()
DEFAULTS=()

while (( $# > 0 )); do
  case "$1" in
    --max-lag) MAX_LAG="${2:?--max-lag needs seconds}"; shift 2 ;;
    --expiry) EXPIRY="${2:?--expiry needs seconds}"; shift 2 ;;
    --host) SRC_HOST="${2:?--host needs a host}"; shift 2 ;;
    --port) CONN+=(--port "${2:?--port needs a number}"); shift 2 ;;
    --user) CONN+=(--user "${2:?--user needs a name}"); shift 2 ;;
    --defaults-file) DEFAULTS=("--defaults-file=${2:?--defaults-file needs a file}"); shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; REPLICAS+=("$@"); break ;;
    -*) bad_usage "unknown option: $1" ;;
    *) REPLICAS+=("$1"); shift ;;
  esac
done

[[ "$MAX_LAG" =~ ^[0-9]+$ ]] || bad_usage "--max-lag must be a whole number of seconds"
[[ "$EXPIRY" =~ ^[0-9]+$ ]] && (( EXPIRY >= 1 && EXPIRY <= 31536000 )) || bad_usage "--expiry must be from 1 to 31536000 seconds"
(( ${#REPLICAS[@]} > 0 )) || bad_usage "give at least one replica host"
# the host names go into the text of the flag: letters, digits and . _ : - only
for h in "${REPLICAS[@]}" ${SRC_HOST:+"$SRC_HOST"}; do
  [[ "$h" =~ ^[A-Za-z0-9._:-]+$ ]] || bad_usage "host name with an unexpected character: $h"
done

# mysql client call for one host; the option file, when given, must come first
client() {
  local host="$1"; shift
  "$MYSQL_BIN" ${DEFAULTS[@]+"${DEFAULTS[@]}"} ${CONN[@]+"${CONN[@]}"} ${host:+--host="$host"} \
    --batch --connect-timeout=10 "$@"
}

# replica_state HOST: prints "<sql running> <lag>" (lag may be NULL), or "unreachable" or "not-a-replica"
replica_state() {
  local out
  out="$(client "$1" -e 'SHOW REPLICA STATUS\G' 2>/dev/null)" \
    || out="$(client "$1" -e 'SHOW SLAVE STATUS\G' 2>/dev/null)" \
    || { echo unreachable; return 0; }
  out="$(tr -d '\r' <<< "$out")"
  if [[ -z "$out" ]]; then echo not-a-replica; return 0; fi
  awk -F': ' '
    /^ *(Replica|Slave)_SQL_Running:/ { run = $2 }
    /^ *Seconds_Behind_(Source|Master):/ { lag = $2 }
    END { print (run == "" ? "?" : run), (lag == "" ? "NULL" : lag) }' <<< "$out"
}

reason=""
worst=-1
worst_host=""
for h in "${REPLICAS[@]}"; do
  state="$(replica_state "$h")"
  case "$state" in
    unreachable)   problem="replica $h cannot be read" ;;
    not-a-replica) problem="replica $h is not a replica" ;;
    *)
      run="${state%% *}"; lag="${state#* }"
      if [[ "$run" != "Yes" ]]; then
        problem="replica $h SQL thread is not running"
      elif ! [[ "$lag" =~ ^[0-9]+$ ]]; then
        problem="replica $h lag $lag"
      else
        problem=""
        if (( lag > worst )); then worst="$lag"; worst_host="$h"; fi
      fi
      ;;
  esac
  if [[ -n "$problem" && -z "$reason" ]]; then reason="$problem"; fi
done
if [[ -z "$reason" ]] && (( worst > MAX_LAG )); then
  reason="replica $worst_host lag $worst s > $MAX_LAG"
fi

if [[ -n "$reason" ]]; then
  echo "$PROG: throttle on: $reason (expires in $EXPIRY s)"
  (( DRY )) || client "$SRC_HOST" -e "CALL partman.throttle_set('$reason', $EXPIRY)" \
    || die "cannot set the flag on the source"
else
  echo "$PROG: throttle off: worst lag $worst s <= $MAX_LAG"
  (( DRY )) || client "$SRC_HOST" -e "CALL partman.throttle_clear()" \
    || die "cannot clear the flag on the source"
fi
