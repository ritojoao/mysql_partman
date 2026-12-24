#!/usr/bin/env bash
# Builds the files a release attaches, from a built dist file. Needs GNU tar and gzip.
#   bin/make-release-bundle.sh <version> <outdir>
# Writes to <outdir> (created if missing):
#   mysql_partman-<version>.tar.gz   dist/mysql_partman--<version>.sql, updates/, bin/, README.md, CHANGELOG.md, LICENSE, NOTICE,
#                                    docs/,
#                                    all under mysql_partman-<version>/: what a user needs to install and to upgrade
#   mysql_partman--<version>.sql     the dist file on its own
#   SHA256SUMS                       checksums of the two files above (sha256sum -c SHA256SUMS)
# Run ./build.sh first. The tarball is reproducible: sorted file list, owner 0:0, one fixed mtime (SOURCE_DATE_EPOCH, else
# the time of the HEAD commit, else 0) and no name or time in the gzip header, so the same commit gives the same bytes.
set -euo pipefail

[[ $# -eq 2 ]] || { echo "usage: make-release-bundle.sh <version> <outdir>" >&2; exit 2; }
VER="$1"
OUT="$2"
[[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "make-release-bundle: version must look like 1.2.3, got '$VER'" >&2; exit 2; }

cd "$(dirname "$0")/.."

if [[ -f VERSION && "$(tr -d '[:space:]' < VERSION)" != "$VER" ]]; then
  echo "make-release-bundle: VERSION says $(tr -d '[:space:]' < VERSION), not $VER" >&2
  exit 1
fi
DIST="dist/mysql_partman--$VER.sql"
[[ -f "$DIST" ]] || { echo "make-release-bundle: $DIST is missing; run ./build.sh first" >&2; exit 1; }
for f in README.md CHANGELOG.md LICENSE NOTICE; do
  [[ -f "$f" ]] || { echo "make-release-bundle: $f is missing" >&2; exit 1; }
done
for d in updates bin docs; do
  [[ -d "$d" ]] || { echo "make-release-bundle: $d/ is missing" >&2; exit 1; }
done

MTIME="${SOURCE_DATE_EPOCH:-}"
if [[ -z "$MTIME" ]]; then
  MTIME="$(git log -1 --format=%ct 2>/dev/null || true)"
fi
MTIME="${MTIME:-0}"

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
TARBALL="mysql_partman-$VER.tar.gz"

LIST="$(mktemp)"
trap 'rm -f "$LIST"' EXIT
{
  echo "$DIST"
  echo README.md
  echo CHANGELOG.md
  echo LICENSE
  echo NOTICE
  find updates bin docs -type f
} | LC_ALL=C sort > "$LIST"

# --no-recursion: every path is listed, directories are not added on their own. -n and no name in gzip: no timestamp.
tar --create --no-recursion --files-from="$LIST" \
    --sort=name --mtime="@$MTIME" --owner=0 --group=0 --numeric-owner \
    --transform "s,^,mysql_partman-$VER/," \
  | gzip -n -9 > "$OUT/$TARBALL"

cp "$DIST" "$OUT/mysql_partman--$VER.sql"

(
  cd "$OUT"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$TARBALL" "mysql_partman--$VER.sql" > SHA256SUMS
  else
    shasum -a 256 "$TARBALL" "mysql_partman--$VER.sql" > SHA256SUMS
  fi
)

echo "$OUT/$TARBALL"
echo "$OUT/mysql_partman--$VER.sql"
echo "$OUT/SHA256SUMS"
