#!/usr/bin/env bash
# Group Replication test: two MySQL members (single-primary), mysql_partman installed on the primary only.
#   tests/replication/group.sh mysql:8.4
#   MPM_REPL_TAG=ops tests/replication/group.sh mysql:8.4      # suffix for names, to run beside another copy
# Creates exactly three docker resources, all removed on exit (success or failure), nothing else is touched:
#   containers mpm-gr-1[-TAG] and mpm-gr-2[-TAG] (--rm, anonymous data volume, removed with docker rm -fv),
#   network mpm-gr-net[-TAG]. No prune. Group Replication does not exist in MariaDB. See docs/replication.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
IMAGE="${1:?usage: tests/replication/group.sh <mysql image>}"
case "$IMAGE" in
  mariadb*|*/mariadb*) echo "Group Replication is MySQL only" >&2; exit 2 ;;
esac
TAG="${MPM_REPL_TAG:+-$MPM_REPL_TAG}"
N1="mpm-gr-1$TAG"
N2="mpm-gr-2$TAG"
NET="mpm-gr-net$TAG"
GROUP_UUID="5e2c1a0c-7a43-4b6e-9d27-0f6f3b1c9a11"
export PW=mpm-test
MEM="${MPM_REPL_MEMORY:-900m}"
command -v timeout >/dev/null 2>&1 || { echo "timeout (coreutils) not found" >&2; exit 2; }
export MPM_CLIENT=mysql MPM_IS_MARIADB=0

# shellcheck source=../lib.sh
source "$ROOT/tests/lib.sh"
unset MPM_HOST
dk() { timeout 180 docker "$@"; }

mysql_client() { timeout 300 docker exec -i -e MYSQL_PWD="$PW" "${TGT:-$N1}" "$MPM_CLIENT" -uroot -h127.0.0.1 "$@"; }
# v1/v2: value on member 1 / 2, never abort; a failing statement shows up as its error text
v1() { local TGT="$N1"; q "$1" 2>&1 || true; }
v2() { local TGT="$N2"; q "$1" 2>&1 || true; }
# on NODE LABEL SQL: pass when the statement succeeds
on() {
  local out TGT="$1"
  if out=$(q "$3" 2>&1); then pass "$2"; else fail "$2" "$out"; fi
}
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "have: $2" "want it to contain: $3"; fi; }

CREATED=()
cleanup() {
  local rc=$? n
  trap - EXIT
  for n in "${CREATED[@]+"${CREATED[@]}"}"; do
    case "$n" in
      "$N1"|"$N2")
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

if dk container inspect "$N1" >/dev/null 2>&1 || dk container inspect "$N2" >/dev/null 2>&1; then
  die "container $N1 or $N2 already exists; remove it with: docker rm -fv $N1 $N2"
fi
if dk network inspect "$NET" >/dev/null 2>&1; then die "network $NET already exists; remove it with: docker network rm $NET"; fi
if ! dk image inspect "$IMAGE" >/dev/null 2>&1; then
  if [[ "${MPM_REPL_PULL:-${CI:-}}" =~ ^(1|true)$ ]]; then
    timeout 900 docker pull -q "$IMAGE" >/dev/null || die "cannot pull $IMAGE"
  else
    die "image $IMAGE is not present; pull it first or set MPM_REPL_PULL=1"
  fi
fi

CREATED+=("net:$NET")
dk network create "$NET" >/dev/null || die "cannot create network $NET"

start() { # name server_id
  CREATED+=("$1")
  dk run -d --rm --pull never --name "$1" --network "$NET" --memory "$MEM" --memory-swap "$MEM" \
    -e MYSQL_ROOT_PASSWORD="$PW" "$IMAGE" --server-id="$2" \
    --log-bin=mpm-bin --gtid-mode=ON --enforce-gtid-consistency=ON --binlog-checksum=NONE \
    --event-scheduler=ON --innodb-buffer-pool-size=128M --report-host="$1" \
    --plugin-load-add=group_replication.so \
    --loose-group-replication-group-name="$GROUP_UUID" \
    --loose-group-replication-local-address="$1:33061" \
    --loose-group-replication-group-seeds="$N1:33061,$N2:33061" \
    --loose-group-replication-start-on-boot=OFF \
    --loose-group-replication-bootstrap-group=OFF \
    --loose-group-replication-recovery-get-public-key=ON >/dev/null || die "cannot start $1"
}
echo "== $IMAGE Group Replication ($N1, $N2 on $NET)"
start "$N1" 1
start "$N2" 2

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
wait_up "$N1" || die "$N1 not ready"
wait_up "$N2" || die "$N2 not ready"
SERVER_VERSION="$(v1 'SELECT VERSION()')"
echo "   server $SERVER_VERSION"

# Start both GTID sets empty (the image init wrote its own transactions), then form the group.
if [[ "$SERVER_VERSION" == 8.0.* || "$SERVER_VERSION" == 8.1.* ]]; then RESET_SQL="RESET MASTER"; else RESET_SQL="RESET BINARY LOGS AND GTIDS"; fi
RECOVERY="CHANGE REPLICATION SOURCE TO SOURCE_USER='root', SOURCE_PASSWORD='$PW' FOR CHANNEL 'group_replication_recovery'"
( TGT="$N1"; q "$RESET_SQL; $RECOVERY" >/dev/null ) || die "reset/recovery channel on $N1 failed"
( TGT="$N2"; q "$RESET_SQL; $RECOVERY" >/dev/null ) || die "reset/recovery channel on $N2 failed"
( TGT="$N1"; q "SET GLOBAL group_replication_bootstrap_group = ON; START GROUP_REPLICATION; SET GLOBAL group_replication_bootstrap_group = OFF" >/dev/null ) \
  || die "cannot bootstrap the group on $N1"

members_online() { # NODE: number of ONLINE members as seen by NODE
  local TGT="$1"; q "SELECT COUNT(*) FROM performance_schema.replication_group_members WHERE MEMBER_STATE = 'ONLINE'" 2>/dev/null || echo 0
}
( TGT="$N2"; q "START GROUP_REPLICATION" >/dev/null ) || die "cannot start group replication on $N2"
for _ in $(seq 1 120); do
  [[ "$(members_online "$N1")" == 2 && "$(members_online "$N2")" == 2 ]] && break
  sleep 1
done
if [[ "$(members_online "$N1")" != 2 ]]; then
  ( TGT="$N1"; q "SELECT MEMBER_HOST, MEMBER_STATE, MEMBER_ROLE FROM performance_schema.replication_group_members" 2>&1 | sed 's/^/# /' ) || true
  timeout 30 docker logs --tail 20 "$N2" 2>&1 | sed 's/^/# /' || true
  die "group did not reach 2 ONLINE members"
fi

# role NODE: MEMBER_ROLE of NODE itself
role() { local TGT="$1"; q "SELECT MEMBER_ROLE FROM performance_schema.replication_group_members WHERE MEMBER_HOST = '$1'" 2>&1 || true; }
# sync FROM TO: wait until TO holds every transaction of FROM
sync() {
  local g="" i TGT
  for i in $(seq 1 60); do
    TGT="$1"
    g=$(q "SELECT REPLACE(@@GLOBAL.gtid_executed, '\n', '')" 2>/dev/null) || g=""
    TGT="$2"
    if [[ -n "$g" && "$(q "SELECT GTID_SUBSET('$g', @@GLOBAL.gtid_executed)" 2>/dev/null)" == 1 ]]; then return 0; fi
    sleep 1
  done
  echo "# $2 did not catch up with $1 within 60 s (gtid: ${g:-?})"
  return 1
}
pnames() {
  "$1" "SET SESSION group_concat_max_len = 1000000;
        SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION SEPARATOR ',')
          FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'ev'"
}

tap_plan 30

# ---- the group
eq "member 1 is PRIMARY" "$(role "$N1")" "PRIMARY"
eq "member 2 is SECONDARY" "$(v1 "SELECT MEMBER_ROLE FROM performance_schema.replication_group_members WHERE MEMBER_HOST = '$N2'")" "SECONDARY"
eq "secondary is super_read_only" "$(v2 'SELECT @@GLOBAL.super_read_only')" "1"
eq "primary is writable" "$(v1 'SELECT @@GLOBAL.super_read_only')" "0"
eq "group is single-primary" "$(v1 'SELECT @@GLOBAL.group_replication_single_primary_mode')" "1"

# ---- install on the primary only
if out=$(timeout 300 docker exec -i -e MYSQL_PWD="$PW" "$N1" "$MPM_CLIENT" -uroot -h127.0.0.1 < "$DIST" 2>&1); then
  pass "install on the primary"
else
  fail "install on the primary" "$out"
fi
sync "$N1" "$N2" || echo "# sync failed: install"
eq "partman routines arrive on the secondary" \
  "$(v2 "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'partman'")" \
  "$(v1 "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'partman'")"
eq "skip_read_only is on" "$(v1 "SELECT value FROM partman.part_settings WHERE name = 'skip_read_only'")" "on"

# ---- maintenance on the primary, partitions reach the secondary
q "CREATE DATABASE app; CREATE TABLE app.ev (id BIGINT NOT NULL, created_at DATETIME NOT NULL, payload VARCHAR(32),
   PRIMARY KEY (id, created_at))" >/dev/null || die "cannot create app.ev"
on "$N1" "create_parent on the primary" "SET timestamp = UNIX_TIMESTAMP('2026-11-10 12:00:00'); SET @partman_quiet = 1;
  CALL partman.create_parent('app.ev', 'created_at', 'time', '1 day', 3)"
eq "primary layout after create_parent" "$(pnames v1)" "p20261110,p20261111,p20261112,p20261113,pmax"
sync "$N1" "$N2" || echo "# sync failed: create_parent"
eq "secondary has the same partitions" "$(pnames v2)" "$(pnames v1)"
on "$N1" "run_maintenance on the primary, ten days later" "SET timestamp = UNIX_TIMESTAMP('2026-11-20 12:00:00'); SET @partman_quiet = 1; CALL partman.run_maintenance()"
has "primary got new partitions" "$(pnames v1)" "p20261123,pmax"
sync "$N1" "$N2" || echo "# sync failed: run_maintenance"
eq "secondary partitions equal the primary's after maintenance" "$(pnames v2)" "$(pnames v1)"

# ---- run_maintenance on the secondary does nothing
layout2="$(pnames v2)"
cfg2="$(v2 'CHECKSUM TABLE partman.part_config' | awk '{print $NF}')"
logn2="$(v2 'SELECT COUNT(*) FROM partman.part_log')"
on "$N2" "run_maintenance on the secondary does not raise" "SET timestamp = UNIX_TIMESTAMP('2026-12-30 12:00:00'); CALL partman.run_maintenance()"
eq "secondary layout unchanged" "$(pnames v2)" "$layout2"
eq "secondary part_config unchanged" "$(v2 'CHECKSUM TABLE partman.part_config' | awk '{print $NF}')" "$cfg2"
eq "secondary part_log unchanged (super_read_only refuses the skip row)" "$(v2 'SELECT COUNT(*) FROM partman.part_log')" "$logn2"
eq "primary layout unchanged by the secondary call" "$(pnames v1)" "$layout2"

# ---- change the primary
U2="$(v2 'SELECT @@GLOBAL.server_uuid')"
on "$N1" "group_replication_set_as_primary(member 2)" "SELECT group_replication_set_as_primary('$U2')"
for _ in $(seq 1 60); do
  [[ "$(role "$N2")" == PRIMARY ]] && break
  sleep 1
done
eq "member 2 is now PRIMARY" "$(role "$N2")" "PRIMARY"
for _ in $(seq 1 60); do
  [[ "$(v1 'SELECT @@GLOBAL.super_read_only')" == 1 ]] && break
  sleep 1
done
eq "member 1 is now super_read_only" "$(v1 'SELECT @@GLOBAL.super_read_only')" "1"
layout1="$(pnames v1)"
cfg1="$(v1 'CHECKSUM TABLE partman.part_config' | awk '{print $NF}')"
on "$N1" "run_maintenance on the old primary does not raise" "SET timestamp = UNIX_TIMESTAMP('2026-12-30 12:00:00'); CALL partman.run_maintenance()"
eq "old primary layout unchanged" "$(pnames v1)" "$layout1"
eq "old primary part_config unchanged" "$(v1 'CHECKSUM TABLE partman.part_config' | awk '{print $NF}')" "$cfg1"
on "$N2" "run_maintenance on the new primary" "SET timestamp = UNIX_TIMESTAMP('2026-11-30 12:00:00'); SET @partman_quiet = 1; CALL partman.run_maintenance()"
has "new primary got new partitions" "$(pnames v2)" "p20261203,pmax"
sync "$N2" "$N1" || echo "# sync failed: new primary maintenance"
eq "old primary receives the partitions" "$(pnames v1)" "$(pnames v2)"

# ---- max_applier_queue is readable from the group
on "$N2" "_load_check reads the applier queue without error" "CALL partman._load_check(NULL, NULL, 1000000, @r); SELECT IF(@r IS NULL, 1, 1/0)"
# limit -1: any value really read (0 or more) exceeds it, so the reason proves the member stats were read
on "$N2" "_load_check reads a real applier queue value" "CALL partman._load_check(NULL, NULL, -1, @r); SELECT IF(@r LIKE 'applier queue % > -1', 1, 1/0)"

tap_finish
(( TAP_FAILED == 0 && TAP_N == TAP_PLAN ))
