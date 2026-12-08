#!/usr/bin/env bash
# Source + replica test: two containers of one image, GTID replication, mysql_partman installed on the source only.
#   tests/replication/run.sh mysql:8.4
#   BINLOG_FORMAT=STATEMENT tests/replication/run.sh mariadb:11.4      # ROW (default), STATEMENT or MIXED
#   MPM_REPL_TAG=ops tests/replication/run.sh mysql:8.4                # suffix for names, to run beside another copy
# Creates exactly three docker resources, all removed on exit (success or failure), nothing else is touched:
#   containers mpm-repl-src[-TAG] and mpm-repl-rep[-TAG] (--rm, anonymous data volume, removed with docker rm -fv),
#   network mpm-repl-net[-TAG]. No prune. See docs/testing.md and docs/replication.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
IMAGE="${1:?usage: tests/replication/run.sh <image>   (BINLOG_FORMAT=ROW|STATEMENT|MIXED, default ROW)}"
BINLOG_FORMAT="${BINLOG_FORMAT:-ROW}"
BINLOG_FORMAT="$(printf '%s' "$BINLOG_FORMAT" | tr '[:lower:]' '[:upper:]')"
case "$BINLOG_FORMAT" in ROW|STATEMENT|MIXED) ;; *) echo "BINLOG_FORMAT must be ROW, STATEMENT or MIXED" >&2; exit 2 ;; esac
TAG="${MPM_REPL_TAG:+-$MPM_REPL_TAG}"
SRC="mpm-repl-src$TAG"
REP="mpm-repl-rep$TAG"
NET="mpm-repl-net$TAG"
export PW=mpm-test
MEM="${MPM_REPL_MEMORY:-900m}"
command -v timeout >/dev/null 2>&1 || { echo "timeout (coreutils) not found" >&2; exit 2; }

case "$IMAGE" in
  mariadb*|*/mariadb*) MARIA=1; export MPM_CLIENT=mariadb MPM_IS_MARIADB=1 ;;
  *) MARIA=0; export MPM_CLIENT=mysql MPM_IS_MARIADB=0 ;;
esac

# shellcheck source=../lib.sh
source "$ROOT/tests/lib.sh"
unset MPM_HOST
dk() { timeout 180 docker "$@"; }

# lib.sh's mysql_client, bounded and aimed at $TGT (the source unless a function sets it): q, sql, do_sql use it.
mysql_client() { timeout 300 docker exec -i -e MYSQL_PWD="$PW" "${TGT:-$SRC}" "$MPM_CLIENT" -uroot -h127.0.0.1 "$@"; }
# Values: never abort the script, a failing statement shows up as its error text in the comparison.
sv() { q "$1" 2>&1 || true; }
rv() { local TGT="$REP"; q "$1" 2>&1 || true; }
do_rep() {
  local out TGT="$REP"
  if out=$(q "$2" 2>&1); then pass "$1"; else fail "$1" "$out"; fi
}
# sq_at DATETIME SQL: SQL on the source in a session whose clock is DATETIME (what tap.set_now does).
sq_at() { q "SET timestamp = UNIX_TIMESTAMP('$1'); SET @partman_quiet = 1; $2"; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "have: $2" "want it to contain: $3"; fi; }
hasnt() { if [[ "$2" != *"$3"* ]]; then pass "$1"; else fail "$1" "have: $2" "want it not to contain: $3"; fi; }
matches() { if [[ "$2" =~ $3 ]]; then pass "$1"; else fail "$1" "have: $2" "want to match: $3"; fi; }

CREATED=()
cleanup() {
  local rc=$? n
  trap - EXIT
  # containers first: a network with a container attached cannot be removed
  for n in "${CREATED[@]+"${CREATED[@]}"}"; do
    case "$n" in
      "$SRC"|"$REP")
        if timeout 60 docker container inspect "$n" >/dev/null 2>&1; then
          timeout 60 docker rm -fv "$n" >/dev/null 2>&1 || echo "# leaked container: $n (docker rm -fv $n)" >&2
        fi ;;
    esac
  done
  for n in "${CREATED[@]+"${CREATED[@]}"}"; do
    if [[ "$n" == "net:$NET" ]] && timeout 60 docker network inspect "$NET" >/dev/null 2>&1; then
      timeout 60 docker network rm "$NET" >/dev/null 2>&1 || echo "# leaked network: $NET (docker network rm $NET)" >&2
    fi
  done
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
die() { echo "FATAL: $*" >&2; exit 1; }

DIST="$("$ROOT/build.sh")" || die "build failed"
[[ -f "$DIST" ]] || die "dist file not found: $DIST"

# Refuse to run over something that already has our names: a leftover of a killed run is removed by hand.
if dk container inspect "$SRC" >/dev/null 2>&1 || dk container inspect "$REP" >/dev/null 2>&1; then
  die "container $SRC or $REP already exists; remove it with: docker rm -fv $SRC $REP"
fi
if dk network inspect "$NET" >/dev/null 2>&1; then die "network $NET already exists; remove it with: docker network rm $NET"; fi

# The image is not pulled unless asked: a pull is slow and fills the disk of a small host.
if ! dk image inspect "$IMAGE" >/dev/null 2>&1; then
  if [[ "${MPM_REPL_PULL:-${CI:-}}" =~ ^(1|true)$ ]]; then
    timeout 900 docker pull -q "$IMAGE" >/dev/null || die "cannot pull $IMAGE"
  else
    die "image $IMAGE is not present; pull it first or set MPM_REPL_PULL=1"
  fi
fi

# Recorded before the call: a call killed by its timeout may still have created the thing.
CREATED+=("net:$NET")
dk network create "$NET" >/dev/null || die "cannot create network $NET"

# Server options. The event scheduler is ON on both servers, so that a replica that ran the event would show it.
# read_only is set after the replication is configured: the image entrypoint must be able to write.
if (( MARIA )); then
  ENV_ARGS=(-e MARIADB_ROOT_PASSWORD="$PW")
  COMMON=(--log-bin=mpm-bin --binlog-format="$BINLOG_FORMAT" --event-scheduler=ON --innodb-buffer-pool-size=128M)
else
  ENV_ARGS=(-e MYSQL_ROOT_PASSWORD="$PW")
  COMMON=(--log-bin=mpm-bin --binlog-format="$BINLOG_FORMAT" --gtid-mode=ON --enforce-gtid-consistency=ON
          --event-scheduler=ON --innodb-buffer-pool-size=128M)
fi

start() { # name server_id
  CREATED+=("$1")
  dk run -d --rm --pull never --name "$1" --network "$NET" --memory "$MEM" --memory-swap "$MEM" \
    "${ENV_ARGS[@]}" "$IMAGE" --server-id="$2" "${COMMON[@]}" >/dev/null || die "cannot start $1"
}
echo "== $IMAGE binlog_format=$BINLOG_FORMAT ($SRC -> $REP on $NET)"
start "$SRC" 1
start "$REP" 2

# The entrypoint runs a socket-only server first; wait for TCP on the real one.
wait_up() {
  local TGT="$1" i
  for i in $(seq 1 150); do
    if q "SELECT 1" >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  echo "# $1 did not come up; last log lines:"
  timeout 30 docker logs --tail 20 "$1" 2>&1 | sed 's/^/# /' || true
  return 1
}
wait_up "$SRC" || die "$SRC not ready"
wait_up "$REP" || die "$REP not ready"
SERVER_VERSION="$(q 'SELECT VERSION()')"
echo "   server $SERVER_VERSION"

# The init of each image wrote its own transactions: start both binary logs and GTID sets empty.
# RESET BINARY LOGS AND GTIDS exists from MySQL 8.2; 8.0, 8.1 and MariaDB have RESET MASTER.
if (( MARIA )) || [[ "$SERVER_VERSION" == 8.0.* || "$SERVER_VERSION" == 8.1.* ]]; then
  RESET_SQL="RESET MASTER"
else
  RESET_SQL="RESET BINARY LOGS AND GTIDS"
fi
q "$RESET_SQL" >/dev/null || die "reset on source failed"
( TGT="$REP"; q "$RESET_SQL" >/dev/null ) || die "reset on replica failed"

if (( MARIA )); then
  CHANGE="STOP SLAVE; SET GLOBAL gtid_slave_pos = '';
    CHANGE MASTER TO MASTER_HOST='$SRC', MASTER_PORT=3306, MASTER_USER='root', MASTER_PASSWORD='$PW', MASTER_USE_GTID=slave_pos;
    START SLAVE"
  RO_SQL="SET GLOBAL read_only = 1"
else
  CHANGE="CHANGE REPLICATION SOURCE TO SOURCE_HOST='$SRC', SOURCE_PORT=3306, SOURCE_USER='root', SOURCE_PASSWORD='$PW',
    SOURCE_AUTO_POSITION=1, GET_SOURCE_PUBLIC_KEY=1; START REPLICA"
  RO_SQL="SET GLOBAL super_read_only = 1; SET GLOBAL read_only = 1"
fi
( TGT="$REP"; q "$CHANGE" >/dev/null ) || die "cannot configure replication"
( TGT="$REP"; q "$RO_SQL" >/dev/null ) || die "cannot set the replica read-only"

# rfield REGEX: one field of SHOW REPLICA STATUS (MySQL names start with Replica_, MariaDB's with Slave_).
# --vertical, not \G: the MySQL 26.10 client refuses \G inside -e ("Unknown command '\G'").
rstatus() { local TGT="$REP"; mysql_client --vertical -e 'SHOW REPLICA STATUS' 2>&1 || true; }
rfield() {
  rstatus | awk -v re="$1" '{ k = $1; sub(/:$/, "", k); if (k ~ re) { sub(/^[^:]*: ?/, ""); print; exit } }'
}

# Poll up to 60 s until the replica holds everything the source has; then print the replica status and fail.
wait_caught_up() {
  local i src="" rep
  for i in $(seq 1 60); do
    if (( MARIA )); then
      src=$(q "SELECT @@GLOBAL.gtid_binlog_pos" 2>/dev/null) || src=""
      rep=$(rv "SELECT @@GLOBAL.gtid_slave_pos")
      if [[ -n "$src" && "$src" == "$rep" ]]; then return 0; fi
    else
      src=$(q "SELECT REPLACE(@@GLOBAL.gtid_executed, '\n', '')" 2>/dev/null) || src=""
      if [[ -n "$src" && "$(rv "SELECT GTID_SUBSET('$src', @@GLOBAL.gtid_executed)")" == 1 ]]; then return 0; fi
    fi
    sleep 1
  done
  echo "# replica did not catch up within 60 s (source: ${src:-?}); replica status:"
  rstatus | sed 's/^/# /'
  return 1
}
# sync LABEL: wait for the replica; a timeout is printed and the assertions after it fail.
sync() { wait_caught_up || echo "# sync failed: $1"; }

# Waits until the IO and SQL threads run (the first connection can take a few seconds).
for _ in $(seq 1 60); do
  if [[ "$(rfield '^(Replica|Slave)_IO_Running$')" == Yes && "$(rfield '^(Replica|Slave)_SQL_Running$')" == Yes ]]; then break; fi
  sleep 1
done

# plist FN: partition name:bound in order for app.ev, read through FN (sv = source, rv = replica).
plist() {
  "$1" "SET SESSION group_concat_max_len = 1000000;
        SELECT GROUP_CONCAT(PARTITION_NAME, ':', IFNULL(PARTITION_DESCRIPTION, '') ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR ',')
          FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'ev'"
}
pnames() {
  "$1" "SET SESSION group_concat_max_len = 1000000;
        SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR ',')
          FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'ev'"
}
# prows FN: name=rows for each partition of app.ev (the names come from the source).
prows() {
  local p out="" names
  names="$(pnames sv)"
  for p in ${names//,/ }; do out+="$p=$("$1" "SELECT COUNT(*) FROM app.ev PARTITION (\`$p\`)") "; done
  printf '%s' "$out"
}
cksum() { "$1" "CHECKSUM TABLE app.ev" | awk '{print $NF}'; }
logn() { "$1" "SELECT COUNT(*) FROM partman.part_log"; }

tap_plan 48

# ---- the pair
eq "source binlog_format is $BINLOG_FORMAT" "$(sv 'SELECT @@GLOBAL.binlog_format')" "$BINLOG_FORMAT"
eq "replica binlog_format is $BINLOG_FORMAT" "$(rv 'SELECT @@GLOBAL.binlog_format')" "$BINLOG_FORMAT"
if (( MARIA )); then
  eq "replica is read only" "$(rv 'SELECT @@GLOBAL.read_only')" "1"
else
  eq "replica is read only and super read only" "$(rv 'SELECT @@GLOBAL.read_only + @@GLOBAL.super_read_only')" "2"
fi
eq "IO and SQL threads run before the install" \
  "$(rfield '^(Replica|Slave)_IO_Running$')/$(rfield '^(Replica|Slave)_SQL_Running$')" "Yes/Yes"

# ---- install on the source only
if out=$(timeout 300 docker exec -i -e MYSQL_PWD="$PW" "$SRC" "$MPM_CLIENT" -uroot -h127.0.0.1 < "$DIST" 2>&1); then
  pass "install on the source"
else
  fail "install on the source" "$out"
fi
sync "install"
TABLES_SQL="SET SESSION group_concat_max_len = 1000000; SELECT GROUP_CONCAT(TABLE_NAME ORDER BY TABLE_NAME) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 'partman'"
ROUT_SQL="SET SESSION group_concat_max_len = 1000000; SELECT GROUP_CONCAT(ROUTINE_TYPE, ':', ROUTINE_NAME ORDER BY ROUTINE_TYPE, ROUTINE_NAME) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'partman'"
EV_SQL="SELECT GROUP_CONCAT(EVENT_NAME ORDER BY EVENT_NAME) FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman'"
src_tables="$(sv "$TABLES_SQL")"
has "source has the partman tables" "$src_tables" "part_config"
eq "partman tables arrive on the replica" "$(rv "$TABLES_SQL")" "$src_tables"
src_rout="$(sv "$ROUT_SQL")"
eq "partman routines arrive on the replica" "$(rv "$ROUT_SQL")" "$src_rout"
has "the routines include run_maintenance" "$src_rout" "PROCEDURE:run_maintenance"
# Two events: run_maintenance_event (ENABLED) and partition_data_async_event (created DISABLED, see
# sql/events/partition_data_async_event.sql). The status checks below are about run_maintenance_event.
eq "partman events arrive on the replica" "$(rv "$EV_SQL")" "partition_data_async_event,run_maintenance_event"
MNT_EV="EVENT_SCHEMA = 'partman' AND EVENT_NAME = 'run_maintenance_event'"
eq "event is ENABLED on the source" "$(sv "SELECT STATUS FROM information_schema.EVENTS WHERE $MNT_EV")" "ENABLED"
matches "event is replica-side disabled on the replica" \
  "$(rv "SELECT STATUS FROM information_schema.EVENTS WHERE $MNT_EV")" '^(SLAVESIDE_DISABLED|REPLICA_SIDE_DISABLED)$'
eq "event never ran on the replica" \
  "$(rv "SELECT IFNULL(LAST_EXECUTED, 'never') FROM information_schema.EVENTS WHERE $MNT_EV")" "never"

# ---- create_parent on the source
q "CREATE DATABASE app; CREATE TABLE app.ev (id BIGINT NOT NULL, created_at DATETIME NOT NULL, payload VARCHAR(32),
   PRIMARY KEY (id, created_at))" >/dev/null || die "cannot create app.ev"
do_sql "create_parent on the source" "SET timestamp = UNIX_TIMESTAMP('2026-11-10 12:00:00'); SET @partman_quiet = 1;
  CALL partman.create_parent('app.ev', 'created_at', 'time', '1 day', 3)"
eq "source layout after create_parent" "$(pnames sv)" "p20261110,p20261111,p20261112,p20261113,pmax"
sq_at '2026-11-10 12:00:00' "INSERT INTO app.ev VALUES (1, '2026-11-10 12:00:00', 'a'), (2, '2026-11-11 12:00:00', 'b'),
  (3, '2026-11-12 12:00:00', 'c'), (4, '2026-11-13 12:00:00', 'd')" >/dev/null || echo "# setup statement failed; the assertions below will show it"
sync "create_parent"
eq "replica partitions (name and bound) equal the source's" "$(plist rv)" "$(plist sv)"
eq "rows per partition equal" "$(prows rv)" "$(prows sv)"

# ---- run_maintenance on the source, ten days later
do_sql "run_maintenance on the source" "SET timestamp = UNIX_TIMESTAMP('2026-11-20 12:00:00'); SET @partman_quiet = 1; CALL partman.run_maintenance()"
has "source got new partitions" "$(pnames sv)" "p20261123,pmax"
sync "run_maintenance"
eq "replica partitions equal the source's after maintenance" "$(plist rv)" "$(plist sv)"
eq "part_config rows equal" "$(rv 'SELECT COUNT(*) FROM partman.part_config')" "$(sv 'SELECT COUNT(*) FROM partman.part_config')"
eq "part_log rows equal" "$(logn rv)" "$(logn sv)"
eq "maintenance_last_run equal" "$(rv 'SELECT maintenance_last_run FROM partman.part_config')" "$(sv 'SELECT maintenance_last_run FROM partman.part_config')"

# ---- retention drop
sq_at '2026-11-20 12:00:00' "INSERT INTO app.ev VALUES (11, '2026-11-14 12:00:00', 'e'), (12, '2026-11-15 12:00:00', 'f'),
  (13, '2026-11-16 12:00:00', 'g'), (14, '2026-11-17 12:00:00', 'h'), (15, '2026-11-18 12:00:00', 'i'),
  (16, '2026-11-19 12:00:00', 'j'), (17, '2026-11-20 12:00:00', 'k');
  UPDATE partman.part_config SET retention = '5 day', retention_keep_table = 0 WHERE table_name = 'ev'" >/dev/null || echo "# setup statement failed; the assertions below will show it"
do_sql "run_maintenance with retention on the source" "SET timestamp = UNIX_TIMESTAMP('2026-11-19 23:59:59'); SET @partman_quiet = 1; CALL partman.run_maintenance()"
hasnt "source dropped the expired partition" "$(pnames sv)" "p20261110"
has "source kept the partition that is partly expired" "$(pnames sv)" "p20261114"
sync "retention"
eq "the drop reaches the replica: partitions equal" "$(plist rv)" "$(plist sv)"
eq "rows per partition equal after the drop" "$(prows rv)" "$(prows sv)"
eq "part_log rows equal after retention" "$(logn rv)" "$(logn sv)"

# ---- partition_data_proc drains pmax
sq_at '2026-11-20 12:00:00' "INSERT INTO app.ev
  SELECT 1000 + a.N + b.N * 10, TIMESTAMP('2026-12-01 06:00:00') + INTERVAL (a.N + b.N * 10) DAY, 'drain'
    FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
         (SELECT 0 N UNION SELECT 1 UNION SELECT 2) b" >/dev/null || echo "# setup statement failed; the assertions below will show it"
sync "pmax rows"
eq "30 rows wait in pmax on the replica" "$(rv 'SELECT COUNT(*) FROM app.ev PARTITION (pmax)')" "30"
do_sql "partition_data_proc drains pmax on the source" "SET timestamp = UNIX_TIMESTAMP('2026-11-20 12:00:00'); SET @partman_quiet = 1;
  CALL partman.partition_data_proc('app.ev', NULL, '{\"batch_size\": 10}')"
eq "pmax is empty on the source" "$(sv 'SELECT COUNT(*) FROM app.ev PARTITION (pmax)')" "0"
sync "partition_data_proc"
eq "pmax is empty on the replica" "$(rv 'SELECT COUNT(*) FROM app.ev PARTITION (pmax)')" "0"
eq "rows per partition equal after the drain" "$(prows rv)" "$(prows sv)"
eq "partitions equal after the drain" "$(plist rv)" "$(plist sv)"
eq "CHECKSUM TABLE equal" "$(cksum rv)" "$(cksum sv)"
eq "part_log rows equal after the drain" "$(logn rv)" "$(logn sv)"

# ---- run_maintenance on the read-only replica (last: on MariaDB a SUPER account still writes its own skipped row)
SKIP_SQL="SELECT COUNT(*) FROM partman.part_log WHERE action = 'maintenance' AND status = 'skipped'"
OTHER_SQL="SELECT COUNT(*) FROM partman.part_log WHERE NOT (action = 'maintenance' AND status = 'skipped')"
# rows added since rep_skipped; an error text instead of a number is shown as it is, not fed to arithmetic
skip_delta() {
  local now; now="$(rv "$SKIP_SQL")"
  if [[ "$now" =~ ^[0-9]+$ && "$rep_skipped" =~ ^[0-9]+$ ]]; then echo $(( now - rep_skipped )); else echo "error: $now / $rep_skipped"; fi
}
rep_layout="$(plist rv)"
rep_cfg="$(rv 'CHECKSUM TABLE partman.part_config' | awk '{print $NF}')"
rep_skipped="$(rv "$SKIP_SQL")"
rep_other="$(rv "$OTHER_SQL")"
do_rep "run_maintenance on the replica does not raise" "CALL partman.run_maintenance()"
eq "replica layout unchanged" "$(plist rv)" "$rep_layout"
eq "replica part_config unchanged" "$(rv 'CHECKSUM TABLE partman.part_config' | awk '{print $NF}')" "$rep_cfg"
if (( MARIA )); then
  # read_only only: the account has SUPER, so the skip row is written (locally, not on the source)
  eq "replica logs one skipped row (MariaDB, read_only only)" "$(skip_delta)" "1"
else
  # super_read_only refuses the INSERT of the skip row: the call returns and nothing is written
  eq "replica logs nothing (super_read_only refuses the skip row)" "$(skip_delta)" "0"
fi
eq "no other part_log row on the replica" "$(rv "$OTHER_SQL")" "$rep_other"
eq "replica data unchanged: CHECKSUM TABLE equals the source's" "$(cksum rv)" "$(cksum sv)"

# ---- the replica at the end
sync "end"
eq "replica SQL thread runs" "$(rfield '^(Replica|Slave)_SQL_Running$')" "Yes"
eq "no SQL error (Last_SQL_Errno)" "$(rfield '^Last_SQL_Errno$')" "0"
eq "replica IO thread runs" "$(rfield '^(Replica|Slave)_IO_Running$')" "Yes"
eq "no IO error (Last_IO_Errno)" "$(rfield '^Last_IO_Errno$')" "0"
if (( MARIA )); then
  eq "GTID positions equal (source binlog, replica slave pos)" "$(rv 'SELECT @@GLOBAL.gtid_slave_pos')" "$(sv 'SELECT @@GLOBAL.gtid_binlog_pos')"
else
  g="$(sv "SELECT REPLACE(@@GLOBAL.gtid_executed, '\n', '')")"
  eq "GTID sets equal" "$(rv "SELECT GTID_SUBSET('$g', @@GLOBAL.gtid_executed) + GTID_SUBSET(REPLACE(@@GLOBAL.gtid_executed, '\n', ''), '$g')")" "2"
fi
if [[ "$BINLOG_FORMAT" == STATEMENT ]]; then
  echo "# unsafe-statement lines in the source log: $(timeout 30 docker logs "$SRC" 2>&1 | grep -ci 'unsafe' || true) (information only; the CHECKSUM assertions decide)"
fi

tap_finish
(( TAP_FAILED == 0 && TAP_N == TAP_PLAN ))
