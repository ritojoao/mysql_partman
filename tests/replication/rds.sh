#!/usr/bin/env bash
# RDS-style restrictions test: one server set up the way an RDS or Aurora instance is, and the install and a
# maintenance run done by the master user only.
#   tests/replication/rds.sh mysql:8.4
#   tests/replication/rds.sh mariadb:11.8
#   MPM_REPL_TAG=ops tests/replication/rds.sh mysql:8.4        # suffix for the name, to run beside another copy
# What it reproduces: the binary log on, log_bin_trust_function_creators = 0 (the parameter group default of RDS
# MySQL), event_scheduler = OFF (the default there), and a master user "admin" that has the RDS master
# privileges (everything an RDS master has) without SUPER, so that SET GLOBAL is refused. What it does not
# reproduce: a real RDS or Aurora instance (parameter group plumbing, rdsadmin, Aurora storage, IAM, failover).
# It is a simulation of the restrictions; docs/managed_services.md says what is still unverified on a real one.
# Creates exactly one docker resource, removed on exit (success or failure): container mpm-rds[-TAG]
# (--rm, anonymous data volume, removed with docker rm -fv). No network, no prune.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
IMAGE="${1:?usage: tests/replication/rds.sh <mysql or mariadb image>}"
TAG="${MPM_REPL_TAG:+-$MPM_REPL_TAG}"
NAME="mpm-rds$TAG"
export PW=mpm-test
MEM="${MPM_REPL_MEMORY:-900m}"
command -v timeout >/dev/null 2>&1 || { echo "timeout (coreutils) not found" >&2; exit 2; }
case "$IMAGE" in
  mariadb*|*/mariadb*) export MPM_CLIENT=mariadb MPM_IS_MARIADB=1 ;;
  *) export MPM_CLIENT=mysql MPM_IS_MARIADB=0 ;;
esac

# shellcheck source=../lib.sh
source "$ROOT/tests/lib.sh"
unset MPM_HOST
dk() { timeout 180 docker "$@"; }

ADMIN_PW=admin-pw
AS=root
# every statement runs as $AS: root for setup (the "parameter group"), admin for what the master user does
mysql_client() {
  local pw="$PW"; [[ "$AS" == admin ]] && pw="$ADMIN_PW"
  timeout 300 docker exec -i -e MYSQL_PWD="$pw" "$NAME" "$MPM_CLIENT" -u"$AS" -h127.0.0.1 "$@"
}
# a SQL as USER, never aborting: a failing statement shows up as its error text
as() { local AS="$1"; q "$2" 2>&1 || true; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "have: $2" "want it to contain: $3"; fi; }

cleanup() {
  local rc=$?
  trap - EXIT
  if timeout 60 docker container inspect "$NAME" >/dev/null 2>&1; then
    timeout 60 docker rm -fv "$NAME" >/dev/null 2>&1 || echo "# leaked container: $NAME (docker rm -fv $NAME)" >&2
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
die() { echo "FATAL: $*" >&2; exit 1; }

DIST="$("$ROOT/build.sh")" || die "build failed"
[[ -f "$DIST" ]] || die "dist file not found: $DIST"

if dk container inspect "$NAME" >/dev/null 2>&1; then die "container $NAME already exists; remove it with: docker rm -fv $NAME"; fi
if ! dk image inspect "$IMAGE" >/dev/null 2>&1; then
  if [[ "${MPM_REPL_PULL:-${CI:-}}" =~ ^(1|true)$ ]]; then
    timeout 900 docker pull -q "$IMAGE" >/dev/null || die "cannot pull $IMAGE"
  else
    die "image $IMAGE is not present; pull it first or set MPM_REPL_PULL=1"
  fi
fi

echo "== $IMAGE RDS-style restrictions ($NAME)"
dk run -d --rm --pull never --name "$NAME" --memory "$MEM" --memory-swap "$MEM" \
  -e MYSQL_ROOT_PASSWORD="$PW" "$IMAGE" --server-id=7 --log-bin=mpm-bin \
  --log-bin-trust-function-creators=0 --event-scheduler=OFF --innodb-buffer-pool-size=128M >/dev/null \
  || die "cannot start $NAME"
for i in $(seq 1 150); do
  if q "SELECT 1" >/dev/null 2>&1; then break; fi
  [[ "$i" == 150 ]] && { timeout 30 docker logs --tail 20 "$NAME" 2>&1 | sed 's/^/# /' || true; die "$NAME not ready"; }
  sleep 1
done
echo "   server $(q 'SELECT VERSION()')"

# The master user of an RDS instance: every object privilege, GRANT OPTION, no SUPER, FILE or SHUTDOWN.
q "CREATE USER 'admin'@'%' IDENTIFIED BY '$ADMIN_PW';
   GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, DROP, RELOAD, PROCESS, REFERENCES, INDEX, ALTER, SHOW DATABASES,
         CREATE TEMPORARY TABLES, LOCK TABLES, EXECUTE, REPLICATION SLAVE, REPLICATION CLIENT, CREATE VIEW,
         SHOW VIEW, CREATE ROUTINE, ALTER ROUTINE, EVENT, TRIGGER, CREATE USER ON *.* TO 'admin'@'%' WITH GRANT OPTION;
   CREATE DATABASE app;
   CREATE TABLE app.ev (id BIGINT NOT NULL, created_at DATETIME NOT NULL, payload VARCHAR(32), PRIMARY KEY (id, created_at))" \
  >/dev/null || die "cannot create the master user"

tap_plan 15

# ---- the restrictions are really there
grants="$(AS=admin q "SHOW GRANTS FOR CURRENT_USER()")"
if grep -Eiq '\bSUPER\b|ALL PRIVILEGES|SYSTEM_VARIABLES_ADMIN|BINLOG ADMIN' <<< "$grants"; then
  fail "the master user has no SUPER" "$grants"
else
  pass "the master user has no SUPER"
fi
has "SET GLOBAL is refused for the master user (error 1227)" "$(as admin 'SET GLOBAL event_scheduler = ON')" "ERROR 1227"
eq "event_scheduler is OFF, as in a default RDS parameter group" "$(q 'SELECT @@GLOBAL.event_scheduler')" "OFF"
eq "binary log is on" "$(q 'SELECT @@GLOBAL.log_bin')" "1"
eq "log_bin_trust_function_creators is 0" "$(q 'SELECT @@GLOBAL.log_bin_trust_function_creators')" "0"

# ---- install as the master user
out="$(AS=admin timeout 300 docker exec -i -e MYSQL_PWD="$ADMIN_PW" "$NAME" "$MPM_CLIENT" -uadmin -h127.0.0.1 < "$DIST" 2>&1 || true)"
if [[ "$out" == *"ERROR 1419"* && "$out" == *"log_bin_trust_function_creators"* ]]; then
  pass "install as the master user fails with error 1419 naming log_bin_trust_function_creators"
else
  fail "install without the parameter group change fails with error 1419" "$out"
fi
# the parameter group change (an administrator action, not the master user's)
q "SET GLOBAL log_bin_trust_function_creators = 1"
if out="$(timeout 300 docker exec -i -e MYSQL_PWD="$ADMIN_PW" "$NAME" "$MPM_CLIENT" -uadmin -h127.0.0.1 < "$DIST" 2>&1)"; then
  pass "install as the master user works once the parameter is set"
else
  fail "install as the master user works once the parameter is set" "$out"
fi
eq "every routine has the master user as definer" \
  "$(q "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'partman' AND DEFINER <> 'admin@%'")" "0"
eq "the maintenance event is installed" \
  "$(q "SELECT COUNT(*) FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman' AND EVENT_NAME = 'run_maintenance_event'")" "1"
eq "the event has never run (scheduler OFF)" \
  "$(q "SELECT COUNT(*) FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman' AND EVENT_NAME = 'run_maintenance_event' AND LAST_EXECUTED IS NOT NULL")" "0"

# ---- the master user manages partitions by hand, which is the way without the scheduler
if out=$(as admin "SET timestamp = UNIX_TIMESTAMP('2026-11-10 12:00:00'); SET @partman_quiet = 1;
    CALL partman.create_parent('app.ev', 'created_at', 'time', '1 day', 3)") && [[ "$out" != *ERROR* ]]; then
  pass "create_parent as the master user"
else
  fail "create_parent as the master user" "$out"
fi
eq "layout after create_parent" "$(parts app ev)" "p20261110,p20261111,p20261112,p20261113,pmax"
if out=$(as admin "SET timestamp = UNIX_TIMESTAMP('2026-11-20 12:00:00'); SET @partman_quiet = 1; CALL partman.run_maintenance()") && [[ "$out" != *ERROR* ]]; then
  pass "run_maintenance by hand as the master user"
else
  fail "run_maintenance by hand as the master user" "$out"
fi
has "maintenance made the new partitions" "$(parts app ev)" "p20261123,pmax"
has "the status view answers for the master user" "$(as admin "SELECT COUNT(*) FROM partman.status")" "1"

tap_finish
exit "$TAP_FAILED"
