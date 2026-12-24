#!/usr/bin/env bash
# Upgrade an installed mysql_partman to the version of the dist file: detect the installed version,
# apply the update scripts in order, then reinstall the routines from the dist file.
# The mysql_partman counterpart of pg_partman's ALTER EXTENSION pg_partman UPDATE.
set -euo pipefail

usage() {
  cat <<'EOF'
usage: bin/upgrade.sh [--dry-run] [--dist FILE] [--updates DIR] -- <mysql client args...>

Reads partman.version(), applies updates/mysql_partman--<from>--<to>.sql from the installed version up to
the version of the dist file, then applies the dist file (routines, views and the event).

  --dry-run      print the files that would be applied, in order, and apply nothing
  --dist FILE    dist file to install (default: dist/mysql_partman--<VERSION>.sql when this repository has a
                 VERSION file, else the single dist/mysql_partman--*.sql)
  --updates DIR  directory of update scripts (default: updates/ of this repository)

Everything after -- is passed to the mysql client, for example: -- -h db.example.com -u admin -p
The client binary is $MPM_CLIENT, else $MYSQL (default mysql). The script never reads or sets a password itself.

If the installed version already equals the dist version, it prints "already at X" and still applies the
dist file again: the routines use DROP IF EXISTS, so this is safe. A newer installed version is refused.
An update script that answers "partman: update <from>--<to> already applied" is skipped, so a run that
stopped half way can be repeated.
Exit codes: 0 done, 1 error, 2 partman is not installed, 64 usage.
EOF
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLIENT="${MPM_CLIENT:-${MYSQL:-mysql}}"
DRY=0
DIST=""
UPDATES="$ROOT/updates"

while (( $# > 0 )); do
  case "$1" in
    --dry-run) DRY=1; shift ;;
    --dist)
      [[ $# -ge 2 && -n $2 ]] || { echo "upgrade.sh: --dist needs a file" >&2; exit 64; }
      DIST="$2"; shift 2 ;;
    --updates)
      [[ $# -ge 2 && -n $2 ]] || { echo "upgrade.sh: --updates needs a directory" >&2; exit 64; }
      UPDATES="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    *) echo "upgrade.sh: unknown option: $1" >&2; usage >&2; exit 64 ;;
  esac
done

die() { echo "upgrade.sh: $*" >&2; exit 1; }

# version_gt A B: true when A is a higher version than B (numeric per part, 0.10.0 > 0.9.0).
version_gt() {
  [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" == "$1" ]]
}

# dist file and target version
if [[ -z "$DIST" && -f "$ROOT/VERSION" ]]; then
  # a clone keeps the install files of older releases in dist/: take the one of VERSION
  DIST="$ROOT/dist/mysql_partman--$(tr -d '[:space:]' < "$ROOT/VERSION").sql"
elif [[ -z "$DIST" ]]; then
  shopt -s nullglob
  found=("$ROOT"/dist/mysql_partman--*.sql)
  shopt -u nullglob
  (( ${#found[@]} == 1 )) || die "expected exactly one dist/mysql_partman--*.sql in $ROOT, found ${#found[@]}; use --dist FILE"
  DIST="${found[0]}"
fi
[[ -f "$DIST" ]] || die "dist file not found: $DIST"
[[ -d "$UPDATES" ]] || die "updates directory not found: $UPDATES"
base="$(basename "$DIST")"
[[ "$base" =~ ^mysql_partman--([0-9]+(\.[0-9]+)*)\.sql$ ]] || die "cannot read a version from the dist file name: $base"
TARGET="${BASH_REMATCH[1]}"

# installed version
have_schema="$("$CLIENT" "$@" -N -B -e "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = 'partman'")" \
  || die "could not query the server"
if [[ "$have_schema" != "1" ]]; then
  echo "partman: not installed; load the dist file instead"
  exit 2
fi
INSTALLED="$("$CLIENT" "$@" -N -B -e "SELECT partman.version()")" || die "could not read partman.version()"
INSTALLED="${INSTALLED//[[:space:]]/}"
[[ -n "$INSTALLED" ]] || die "partman.version() returned nothing"

if version_gt "$INSTALLED" "$TARGET"; then
  die "installed version $INSTALLED is newer than the dist file $TARGET; refusing to downgrade"
fi

# the chain of update scripts
FILES=()
cur="$INSTALLED"
if [[ "$cur" == "$TARGET" ]]; then
  echo "already at $TARGET"
fi
while [[ "$cur" != "$TARGET" ]]; do
  shopt -s nullglob
  links=("$UPDATES"/mysql_partman--"$cur"--*.sql)
  shopt -u nullglob
  (( ${#links[@]} > 0 )) || die "no update script from $cur in $UPDATES (expected mysql_partman--$cur--<to>.sql); the chain to $TARGET is broken"
  (( ${#links[@]} == 1 )) || die "several update scripts from $cur in $UPDATES"
  name="$(basename "${links[0]}")"
  [[ "$name" =~ ^mysql_partman--[0-9.]+--([0-9]+(\.[0-9]+)*)\.sql$ ]] || die "cannot read a version from $name"
  next="${BASH_REMATCH[1]}"
  version_gt "$next" "$TARGET" && die "update script $name goes past the dist version $TARGET"
  FILES+=("${links[0]}")
  cur="$next"
done

if (( DRY )); then
  echo "dry run: installed $INSTALLED, target $TARGET, nothing applied"
  for f in ${FILES[@]+"${FILES[@]}"} "$DIST"; do echo "  $(basename "$f")"; done
  exit 0
fi

ERRF="$(mktemp)"
trap 'rm -f "$ERRF"' EXIT

for f in ${FILES[@]+"${FILES[@]}"} "$DIST"; do
  name="$(basename "$f")"
  echo "applying $name"
  # stderr still reaches the terminal as it comes (tee), and is kept to recognise an update already applied
  if ! { "$CLIENT" "$@" < "$f" 2>&1 1>&3 | tee "$ERRF" >&2; } 3>&1; then
    step="${name#mysql_partman--}"; step="${step%.sql}"
    if [[ "$f" != "$DIST" ]] && grep -qF "partman: update $step already applied" "$ERRF"; then
      echo "skipping $name: already applied"
      continue
    fi
    die "failed on $name; stopped"
  fi
done
echo "upgraded $INSTALLED -> $TARGET"
