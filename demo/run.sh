#!/usr/bin/env bash
# Starts a throwaway MySQL, plays demo.sql against it and removes everything at the end.
set -euo pipefail
cd "$(dirname "$0")"
trap 'docker compose down -v >/dev/null 2>&1' EXIT
docker compose up -d --wait
# --force: the first INSERT fails on purpose.
docker compose exec -T -e MYSQL_PWD=demo mysql \
  sh -c 'mysql -h 127.0.0.1 -uroot --force --unbuffered --table --verbose < /demo.sql' 2>&1
