#!/usr/bin/env bash
# throttle_on_replica_lag.sh: an example watcher for cron. It reads the lag of the async replicas and turns the
# external throttle flag of the source on or off, so that partition_data_proc and undo_partition_proc pause while a
# replica is behind (the max_lag idea of gh-ost and pt-online-schema-change, with the flag kept on the source because
# a source cannot read the lag of its async replicas in SQL).
#
#   throttle_on_replica_lag.sh [options] --max-lag SECONDS REPLICA_HOST...
#
# For each replica it runs SHOW ALL SLAVES STATUS (MariaDB: every replication connection, named ones too), else SHOW
# REPLICA STATUS (Seconds_Behind_Source), else SHOW SLAVE STATUS (MySQL before 8.0.22). With several
# replication channels on one replica, the largest lag counts, and a channel whose SQL thread is stopped or whose lag
# is NULL (or not a whole number) counts as lagging. When the worst lag is over --max-lag, or a replica's SQL thread is
# stopped, its lag is NULL or unknown, it is not a replica or it cannot be read, it sets the flag on the source with
# the reason 'throttle_on_replica_lag: replica <host> lag <n> s > <max>' (or '... replica <host> cannot be read' and so
# on) and the expiry;
# otherwise it clears the flag. The flag expires by itself after --expiry seconds, so when this script stops running
# (cron died, host down) the moves resume after that time instead of staying blocked.
# Run it every minute or so, with --expiry at least twice the interval.
#
# Ownership: the watcher owns only a flag whose reason starts with the tag 'throttle_on_replica_lag: ' (every reason
# it writes does). It clears the flag only when the current reason starts with that tag, and it sets the flag only
# when there is no row, the row is its own or the row has expired, in each case in ONE statement (no race). A flag an
# operator set by hand with partman.throttle_set (any reason not starting with the tag) is never cleared or
# overwritten by this script, so do not start a manual reason with the tag. Because it works on the table directly,
# the account needs SELECT, INSERT, UPDATE and DELETE on partman.part_throttle on the source, not only EXECUTE.
#
#   --max-lag SECONDS      lag above which the flag is set (required, 0 or more)
#   --expiry SECONDS       seconds the flag lasts when set (default 120, 1 to 31536000)
#   --query-timeout SECONDS  longest one client call may take (default 20, 1 to 3600); a replica that does not answer
#                          in time cannot be read. Needs timeout or gtimeout (GNU coreutils) on the PATH: without one of
#                          them only the connection is bounded (10 s)
#   --host HOST            the source (default: the local server, through the client defaults)
#   --port N, --user USER  connection, used for the source and for every replica
#   --defaults-file FILE   mysql option file with the credentials ([client]); read instead of the default files
#   --defaults-extra-file FILE   mysql option file read after the default files (mysql --defaults-extra-file)
#   --dry-run              print what would be done, change nothing
#   -h, --help             this text
#
# The same account must work on the source (see Ownership) and on the replicas (REPLICATION CLIENT on MySQL,
# REPLICA MONITOR on MariaDB). Never a password on the command line or in the crontab: use --defaults-extra-file (or
# --defaults-file) with a file of mode 600. The client binary is $MYSQL (default mysql). When a replica cannot be
# read, the client's error goes to stderr and the flag is set.
# Exit codes: 0 done, 1 error, 64 usage.
#
# Example crontab line:
#   * * * * *  /opt/mysql_partman/bin/throttle_on_replica_lag.sh --defaults-extra-file=/etc/partman/throttle.cnf --host src.example.com --user partman_watch --max-lag 30 replica1.example.com replica2.example.com
set -euo pipefail

PROG=throttle_on_replica_lag
# the ownership tag: every reason the script writes starts with it (25 characters, see OWN below)
TAG='throttle_on_replica_lag: '
MYSQL_BIN="${MYSQL:-mysql}"

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed -E 's/^# ?//'; }
die() { echo "$PROG: $*" >&2; exit 1; }
bad_usage() { echo "$PROG: $*" >&2; echo "try: $PROG --help" >&2; exit 64; }

SRC_HOST=""
CONN=()
MAX_LAG=""
EXPIRY=120
QTIMEOUT=20
DRY=0
REPLICAS=()
DEFAULTS=()
DEFAULTS_FILE=""
DEFAULTS_EXTRA=""

while (( $# > 0 )); do
  case "$1" in
    --max-lag=*|--expiry=*|--query-timeout=*|--host=*|--port=*|--user=*) set -- "${1%%=*}" "${1#*=}" "${@:2}" ;;
  esac
  case "$1" in
    --max-lag|--expiry|--query-timeout|--host|--port|--user|--defaults-file|--defaults-extra-file)
      [[ $# -ge 2 && -n $2 ]] || bad_usage "$1 needs a value" ;;
  esac
  case "$1" in
    --max-lag) MAX_LAG="$2"; shift 2 ;;
    --expiry) EXPIRY="$2"; shift 2 ;;
    --query-timeout) QTIMEOUT="$2"; shift 2 ;;
    --host) SRC_HOST="$2"; shift 2 ;;
    --port) CONN+=(--port "$2"); shift 2 ;;
    --user) CONN+=(--user "$2"); shift 2 ;;
    --defaults-file) DEFAULTS_FILE="$2"; shift 2 ;;
    --defaults-file=*) DEFAULTS_FILE="${1#*=}"; shift ;;
    --defaults-extra-file) DEFAULTS_EXTRA="$2"; shift 2 ;;
    --defaults-extra-file=*) DEFAULTS_EXTRA="${1#*=}"; shift ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; REPLICAS+=("$@"); break ;;
    -*) bad_usage "unknown option: $1" ;;
    *) REPLICAS+=("$1"); shift ;;
  esac
done

# base 10 on purpose: a leading zero must not read as octal (08 is an error there, 010 is 8)
[[ "$MAX_LAG" =~ ^[0-9]{1,18}$ ]] || bad_usage "--max-lag must be a whole number of seconds"
MAX_LAG=$((10#$MAX_LAG))
[[ "$EXPIRY" =~ ^[0-9]{1,18}$ ]] || bad_usage "--expiry must be from 1 to 31536000 seconds"
EXPIRY=$((10#$EXPIRY))
(( EXPIRY >= 1 && EXPIRY <= 31536000 )) || bad_usage "--expiry must be from 1 to 31536000 seconds"
[[ "$QTIMEOUT" =~ ^[0-9]{1,18}$ ]] || bad_usage "--query-timeout must be from 1 to 3600 seconds"
QTIMEOUT=$((10#$QTIMEOUT))
(( QTIMEOUT >= 1 && QTIMEOUT <= 3600 )) || bad_usage "--query-timeout must be from 1 to 3600 seconds"
(( ${#REPLICAS[@]} > 0 )) || bad_usage "give at least one replica host"
# the host names go into the text of the flag: letters, digits and . _ : - only
for h in "${REPLICAS[@]}" ${SRC_HOST:+"$SRC_HOST"}; do
  [[ "$h" =~ ^[A-Za-z0-9._:-]+$ ]] || bad_usage "host name with an unexpected character: $h"
done
# the option files must come first on the client command line, --defaults-file before --defaults-extra-file
if [[ -n "$DEFAULTS_FILE" ]]; then DEFAULTS+=("--defaults-file=$DEFAULTS_FILE"); fi
if [[ -n "$DEFAULTS_EXTRA" ]]; then DEFAULTS+=("--defaults-extra-file=$DEFAULTS_EXTRA"); fi

# the time limit of one client call, when this machine has a timeout command that takes -k
LIMIT=()
for t in timeout gtimeout; do
  if "$t" -k 5 5 true >/dev/null 2>&1; then LIMIT=("$t" -k 5 "$QTIMEOUT"); break; fi
done

# mysql client call for one host; the option files, when given, must come first
client() {
  local host="$1"; shift
  ${LIMIT[@]+"${LIMIT[@]}"} "$MYSQL_BIN" ${DEFAULTS[@]+"${DEFAULTS[@]}"} ${CONN[@]+"${CONN[@]}"} ${host:+--host="$host"} \
    --batch --connect-timeout=10 "$@"
}

ERRF="$(mktemp)"
trap 'rm -f "$ERRF"' EXIT

# replica_state HOST: prints "<Yes|No|?> <lag>", or "unreachable" or "not-a-replica". With several channels the
# first word is Yes only when every SQL thread runs, and the lag is the largest one, or NULL when a channel has no
# lag (NULL or not a whole number). The client's error is printed to stderr when the replica cannot be read.
replica_state() {
  local out err rc stmt
  # ALL SLAVES first: on MariaDB the other two show the default connection only. MySQL refuses it.
  for stmt in 'SHOW ALL SLAVES STATUS' 'SHOW REPLICA STATUS' 'SHOW SLAVE STATUS'; do
    rc=0
    # --vertical, not \G: the MySQL 26.10 client refuses \G inside -e ("Unknown command '\G'").
    out="$(client "$1" --vertical -e "$stmt" 2>"$ERRF")" || rc=$?
    (( rc != 0 )) || break
    err="$(tr -d '\r' < "$ERRF")"
    # a time limit (124, 137 or 143) or a lost connection says nothing about the statement: do not try the next one,
    # which on MariaDB would leave the named connections out
    if (( ${#LIMIT[@]} > 0 && (rc == 124 || rc == 137 || rc == 143) )); then err="no answer within $QTIMEOUT s"
    elif [[ "$stmt" == 'SHOW REPLICA STATUS' && "$err" =~ ERROR\ (1045|2002|2003|2005) ]]; then :  # no login: stop here
    elif [[ "$err" != *'ERROR 2006'* && "$err" != *'ERROR 2013'* && "$stmt" != 'SHOW SLAVE STATUS' ]]; then continue
    fi
    echo "$PROG: replica $1: $err" >&2
    echo unreachable; return 0
  done
  out="$(tr -d '\r' <<< "$out")"
  if [[ -z "$out" ]]; then echo not-a-replica; return 0; fi
  awk -F': ' '
    /^ *(Replica|Slave)_SQL_Running:/ { v = $2; gsub(/[ \t]+$/, "", v); seen = 1; if (v != "Yes") stopped = 1 }
    /^ *Seconds_Behind_(Source|Master):/ {
      v = $2; gsub(/[ \t]+$/, "", v)
      if (v ~ /^[0-9]+$/) { n = (length(v) > 9 ? 999999999 : v + 0); if (n > max) max = n; known = 1 }
      else unknown = 1
    }
    END { printf "%s %s\n", (!seen ? "?" : (stopped ? "No" : "Yes")), ((unknown || !known) ? "NULL" : sprintf("%d", max)) }' <<< "$out"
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
        problem="replica $h lag unknown"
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

# The watcher owns the flag only while its reason starts with the tag (an expired row is nobody's). Both
# statements test that in the statement itself, so nothing can change between the test and the write. In the
# UPDATE part the assignments run left to right and a later one sees the earlier ones: reason changes only when
# the test holds, and then to a tagged reason, so the test in expires_at gives the same answer.
OWN="(LEFT(reason, ${#TAG}) = '$TAG' OR (expires_at IS NOT NULL AND expires_at <= UTC_TIMESTAMP()))"
if [[ -n "$reason" ]]; then
  echo "$PROG: throttle on: $reason (expires in $EXPIRY s)"
  # only host names (checked above), digits and fixed words are in the reason: safe in a literal
  reason="${TAG}${reason}"
  reason="${reason:0:255}"
  SET_SQL="INSERT INTO partman.part_throttle (id, reason, set_at, expires_at, set_by)
    VALUES (1, '$reason', UTC_TIMESTAMP(), UTC_TIMESTAMP() + INTERVAL $EXPIRY SECOND, LEFT(USER(), 128))
    ON DUPLICATE KEY UPDATE set_at = IF($OWN, VALUES(set_at), set_at), set_by = IF($OWN, VALUES(set_by), set_by),
      reason = IF($OWN, VALUES(reason), reason), expires_at = IF($OWN, VALUES(expires_at), expires_at)"
  (( DRY )) || client "$SRC_HOST" -e "$SET_SQL" \
    || die "cannot set the flag on the source"
else
  echo "$PROG: throttle off: worst lag $worst s <= $MAX_LAG"
  (( DRY )) || client "$SRC_HOST" -e "DELETE FROM partman.part_throttle WHERE id = 1 AND LEFT(reason, ${#TAG}) = '$TAG'" \
    || die "cannot clear the flag on the source"
fi
