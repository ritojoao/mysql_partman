#!/usr/bin/env bash
# Assemble sql/ into dist/mysql_partman--<VERSION>.sql and print its path.
#   ./build.sh [--definer 'user@host']
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFINER=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --definer)
      [[ $# -ge 2 && -n $2 ]] || { echo "build.sh: --definer needs user@host" >&2; exit 2; }
      DEFINER="$2"; shift 2 ;;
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

# The tables are listed here because their order matters: refuse a file of sql/tables that the list does not have,
# instead of leaving it out of the dist file.
TABLES="part_log part_settings part_async_queue part_throttle part_export"
for f in "$ROOT"/sql/tables/*.sql; do
  t="$(basename "$f" .sql)"
  case " part_config $TABLES " in
    *" $t "*) ;;
    *) echo "build.sh: sql/tables/$t.sql is not in TABLES: add it to build.sh" >&2; exit 1 ;;
  esac
done

# Files of one directory in byte order, by glob: no dependency on ls, which some shells wrap or alias.
emit_dir() {
  local dir="$1" pattern="$2" f
  local LC_ALL=C
  for f in "$dir"/$pattern; do
    [[ -e "$f" ]] || continue
    emit "$f"
  done
}

{
  emit "$ROOT/sql/header.sql"
  emit "$ROOT/sql/guards.sql"
  emit "$ROOT/sql/tables/part_config.sql"
  for t in $TABLES; do emit "$ROOT/sql/tables/$t.sql"; done
  emit_dir "$ROOT/sql/functions" '*.sql'
  emit_dir "$ROOT/sql/procedures" '_*.sql'
  emit_dir "$ROOT/sql/procedures" '[!_]*.sql'
  emit_dir "$ROOT/sql/views" '*.sql'
  emit_dir "$ROOT/sql/events" '*.sql'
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
