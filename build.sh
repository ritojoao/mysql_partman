#!/usr/bin/env bash
# Assemble sql/ into dist/mysql_partman--<VERSION>.sql and print its path.
#   ./build.sh [--definer 'user@host']
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFINER=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --definer) DEFINER="${2:?--definer needs user@host}"; shift 2 ;;
    *) echo "usage: build.sh [--definer 'user@host']" >&2; exit 2 ;;
  esac
done

# The account goes into sed and into generated SQL between backticks: letters, digits and _ . % -
# in the user, the same and : in the host (IPv6). Anything else would break one or the other.
if [[ -n "$DEFINER" ]] && ! [[ "$DEFINER" =~ ^[A-Za-z0-9_.%-]+@[A-Za-z0-9_.%:-]+$ ]]; then
  echo "build.sh: --definer must be user@host, with only letters, digits and _ . % - (host also :): $DEFINER" >&2
  exit 2
fi

VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
OUT="$ROOT/dist/mysql_partman--$VERSION.sql"
mkdir -p "$ROOT/dist"

emit() { cat "$1"; }

{
  emit "$ROOT/sql/header.sql"
  emit "$ROOT/sql/tables/part_config.sql"
  emit "$ROOT/sql/guards.sql"
  for t in part_log part_settings; do emit "$ROOT/sql/tables/$t.sql"; done
  for f in $(cd "$ROOT/sql/functions" && LC_ALL=C ls *.sql | sort); do emit "$ROOT/sql/functions/$f"; done
  for f in $(cd "$ROOT/sql/procedures" && LC_ALL=C ls _*.sql 2>/dev/null | sort); do emit "$ROOT/sql/procedures/$f"; done
  for f in $(cd "$ROOT/sql/procedures" && LC_ALL=C ls [!_]*.sql | sort); do emit "$ROOT/sql/procedures/$f"; done
  for f in $(cd "$ROOT/sql/views" && LC_ALL=C ls *.sql | sort); do emit "$ROOT/sql/views/$f"; done
  for f in $(cd "$ROOT/sql/events" && LC_ALL=C ls *.sql | sort); do emit "$ROOT/sql/events/$f"; done
} > "$OUT.tmp"

if [[ -n "$DEFINER" ]]; then
  d_user="${DEFINER%@*}"; d_host="${DEFINER##*@}"
  sed -E -e "s/^CREATE (FUNCTION|PROCEDURE|EVENT)/CREATE DEFINER=\`$d_user\`@\`$d_host\` \1/" \
         -e "s/^CREATE OR REPLACE VIEW/CREATE OR REPLACE DEFINER=\`$d_user\`@\`$d_host\` SQL SECURITY DEFINER VIEW/" \
         "$OUT.tmp" > "$OUT.tmp2"
  mv "$OUT.tmp2" "$OUT.tmp"
fi

sed "s/@VERSION@/$VERSION/g" "$OUT.tmp" > "$OUT"
rm -f "$OUT.tmp"
echo "$OUT"
