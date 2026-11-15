#!/usr/bin/env bash
# Maintenance benchmark: N time-partitioned tables, high premake, timed run_maintenance.
#   bash tests/bench/bench-maintenance.sh [N_TABLES]      (default 50)
#   MPM_BENCH_PREMAKE=60 MPM_BENCH_IMAGE=mysql:8.4 bash tests/bench/bench-maintenance.sh 5
# Starts one throwaway container, removes it on exit. See docs/benchmarks.md.
set -euo pipefail

N="${1:-50}"
PREMAKE="${MPM_BENCH_PREMAKE:-30}"
IMAGE="${MPM_BENCH_IMAGE:-mysql:8.4}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DIST="$ROOT/dist/mysql_partman--1.2.0.sql"
PW="bench-$$"
C="mpm-bench-$$"

[[ "$N" =~ ^[0-9]+$ ]] && (( N > 0 )) || { echo "usage: $0 [N_TABLES > 0]" >&2; exit 2; }
[[ -f "$DIST" ]] || { echo "missing $DIST" >&2; exit 2; }

cleanup() {
  docker rm -fv "$C" >/dev/null 2>&1 || true
  # anonymous orphan volumes (64 hex names) and untagged images
  docker volume ls -q -f dangling=true 2>/dev/null | grep -E '^[0-9a-f]{64}$' | xargs -r docker volume rm >/dev/null 2>&1 || true
  docker image prune -f >/dev/null 2>&1 || true
}
trap cleanup EXIT

# MariaDB 11+ images ship only the `mariadb` client and use MARIADB_ROOT_PASSWORD
case "$IMAGE" in mariadb:*) CLI=mariadb; PWVAR=MARIADB_ROOT_PASSWORD ;; *) CLI=mysql; PWVAR=MYSQL_ROOT_PASSWORD ;; esac
sql() { docker exec -i -e MYSQL_PWD="$PW" "$C" "$CLI" -uroot -h127.0.0.1 -N -B "$@"; }
now() { date +%s.%N; }

docker run -d --name "$C" --memory 900m -e "$PWVAR=$PW" "$IMAGE" \
  --innodb-buffer-pool-size=64M --performance-schema=ON >/dev/null
for _ in $(seq 1 120); do
  sql -e "SELECT 1" >/dev/null 2>&1 && break
  sleep 1
done
sql -e "SELECT 1" >/dev/null

server="$(sql -e 'SELECT VERSION()')"
sql < "$DIST"

sql -e "CREATE DATABASE bench"
{
  for i in $(seq 1 "$N"); do
    echo "CREATE TABLE bench.t$i (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v VARCHAR(20), PRIMARY KEY (id, created_at));"
  done
} | sql

# Register with premake 1, then raise premake so run_maintenance has partitions to create.
{
  for i in $(seq 1 "$N"); do
    echo "CALL partman.create_parent('bench.t$i', 'created_at', 'time', '1 day', 1);"
  done
} | sql
sql -e "UPDATE partman.part_config SET premake = $PREMAKE WHERE table_schema = 'bench'"

count() { sql -e "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA='bench' AND PARTITION_NAME IS NOT NULL"; }
before="$(count)"

t0="$(now)"; sql -e "CALL partman.run_maintenance()" >/dev/null; t1="$(now)"
after1="$(count)"
t2="$(now)"; sql -e "CALL partman.run_maintenance()" >/dev/null; t3="$(now)"
after2="$(count)"

run1="$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.2f", b-a}')"
run2="$(awk -v a="$t2" -v b="$t3" 'BEGIN{printf "%.2f", b-a}')"
errs="$(sql -e "SELECT COUNT(*) FROM partman.part_log WHERE status='error'")"

echo "server:   $server"
echo "tables:   $N   premake: $PREMAKE   interval: 1 day"
printf '%-34s %10s %12s\n' "step" "seconds" "partitions"
printf '%-34s %10s %12s\n' "after create_parent (premake 1)" "-" "$before"
printf '%-34s %10s %12s\n' "run_maintenance #1 (creates)" "$run1" "$after1"
printf '%-34s %10s %12s\n' "run_maintenance #2 (no work)" "$run2" "$after2"
echo "part_log errors: $errs"
(( errs == 0 )) || { echo "benchmark saw errors in part_log" >&2; exit 1; }
