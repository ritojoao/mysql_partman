#!/usr/bin/env bash
# dump_partition.sh: dump an archived partition table, verify the dump, and only then drop the table.
#
# The tables to dump are the standalone tables that retention leaves behind with retention_keep_table = 1
# (<table>_<partition>, in the same schema or in retention_schema). Counterpart of pg_partman's dump_partition.py.
#
#   dump_partition.sh [options] SCHEMA.TABLE            dump, verify, optionally drop
#   dump_partition.sh [options] --verify DUMPFILE       verify an existing dump, optionally drop
#
# What it does, in order:
#   1. refuses a table that is partitioned (still has partition definitions), is not a base table, or is
#      under partman management (it is then a live table, not an archive);
#   2. counts the rows, runs mysqldump (one INSERT per row, single transaction), compresses;
#   3. writes <dump>.sha256 (sha256sum format) and <dump>.meta (table, row count, server, time);
#   4. verifies: the checksum file is re-read against the dump, the dump decompresses and ends with the
#      mysqldump completion line, its INSERT count equals the recorded row count, and that equals the
#      table's COUNT(*) now (again right before the drop);
#   5. with --drop and only if every check passed: DROP TABLE.
# Any failed check keeps the table, keeps the files and exits 1.
#
# Connection: never a password on the command line. Put the credentials in an option file
# (--defaults-file, mode 600, [client] user/password/host/port) or use the MYSQL_PWD environment variable
# or the login path of your own ~/.my.cnf; --host, --port and --user override the file.
# The account needs SELECT and LOCK TABLES on the table (and DROP with --drop); it does not need PROCESS
# because the dump runs with --no-tablespaces.
set -euo pipefail

PROG=dump_partition
MYSQL_BIN="${MYSQL:-mysql}"
MYSQLDUMP_BIN="${MYSQLDUMP:-mysqldump}"

usage() {
  cat <<'EOF'
usage: dump_partition.sh [options] SCHEMA.TABLE
       dump_partition.sh [options] --verify DUMPFILE

  --defaults-file FILE   mysql option file with the credentials ([client]); read first
  --host HOST, --port N, --user USER
                         connection (the password comes from the option file or MYSQL_PWD)
  --output-dir DIR       where the files go (default: current directory; created if missing)
  --compress gzip|zstd|none
                         compression of the dump (default gzip)
  --drop                 drop the table after the dump verified
  --verify DUMPFILE      do not dump: verify DUMPFILE (checksum, rows, table) and, with --drop, drop its table
  --dry-run              run the read-only checks, print what would be done, change nothing
  -h, --help

Environment: MYSQL and MYSQLDUMP name the client binaries (default mysql, mysqldump).
Exit status: 0 done, 1 a check failed or an error, 2 usage.
EOF
}

die() { echo "$PROG: $*" >&2; exit 1; }
usage_error() { echo "$PROG: $*" >&2; usage >&2; exit 2; }

DEFAULTS="" HOST="" PORT="" USER_NAME="" OUTDIR="." COMPRESS="gzip" DROP=0 DRYRUN=0 VERIFY="" TARGET=""
# need: take the value of option $opt from --opt=value (has_val) or from the next argument.
need() { if (( has_val )); then return; fi; [[ $# -ge 2 ]] || usage_error "$opt needs a value"; val="$2"; SHIFT=2; }
while [[ $# -gt 0 ]]; do
  opt="$1"; val=""
  if [[ "$opt" == --*=* ]]; then val="${opt#*=}"; opt="${opt%%=*}"; has_val=1; else has_val=0; fi
  SHIFT=1
  case "$opt" in
    --defaults-file) need "$@"; DEFAULTS="$val" ;;
    --host)          need "$@"; HOST="$val" ;;
    --port)          need "$@"; PORT="$val" ;;
    --user)          need "$@"; USER_NAME="$val" ;;
    --output-dir)    need "$@"; OUTDIR="$val" ;;
    --compress)      need "$@"; COMPRESS="$val" ;;
    --verify)        need "$@"; VERIFY="$val" ;;
    --drop)          (( has_val )) && usage_error "$opt takes no value"; DROP=1 ;;
    --dry-run)       (( has_val )) && usage_error "$opt takes no value"; DRYRUN=1 ;;
    -h|--help)       usage; exit 0 ;;
    --password|--password=*|-p*) usage_error "a password on the command line is not accepted: use --defaults-file or MYSQL_PWD" ;;
    -*)              usage_error "unknown option: $opt" ;;
    *)               [[ -z "$TARGET" ]] || usage_error "one table at a time"; TARGET="$opt" ;;
  esac
  if (( has_val )); then SHIFT=1; fi
  shift "$SHIFT"
done

case "$COMPRESS" in gzip|zstd|none) ;; *) usage_error "--compress is gzip, zstd or none" ;; esac
if [[ -n "$VERIFY" ]]; then
  [[ -z "$TARGET" ]] || usage_error "--verify takes the dump file, not a table"
else
  [[ -n "$TARGET" ]] || usage_error "give SCHEMA.TABLE or --verify DUMPFILE"
fi
[[ -z "$PORT" || "$PORT" =~ ^[0-9]+$ ]] || usage_error "--port must be a number"
[[ -z "$DEFAULTS" || -f "$DEFAULTS" ]] || die "defaults file not found: $DEFAULTS"

# Connection arguments; --defaults-file has to come first.
CONN=()
[[ -z "$DEFAULTS" ]] || CONN+=("--defaults-file=$DEFAULTS")
[[ -z "$HOST" ]] || CONN+=("--host=$HOST")
[[ -z "$PORT" ]] || CONN+=("--port=$PORT")
[[ -z "$USER_NAME" ]] || CONN+=("--user=$USER_NAME")

mysql_q() { "$MYSQL_BIN" ${CONN[@]+"${CONN[@]}"} --batch --skip-column-names -e "$1"; }

# Identifiers: no quotes, backslash, control characters or leading dash, 1 to 64 characters.
valid_ident() {
  local s="$1"
  [[ -n "$s" && ${#s} -le 64 && "$s" != -* && "$s" != *[\`\'\"\\]* && "$s" != *[[:cntrl:]]* ]]
}
qi() { printf '`%s`' "$1"; }   # valid_ident already excluded backticks

compress_cmd() { case "$COMPRESS" in gzip) gzip -c ;; zstd) zstd -q -c ;; none) cat ;; esac; }
read_cmd() {   # read_cmd FILE: the dump as plain text, by file extension
  case "$1" in *.gz) gzip -dc -- "$1" ;; *.zst) zstd -q -dc -- "$1" ;; *) cat -- "$1" ;; esac
}
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum -- "$1" | cut -d' ' -f1
  else shasum -a 256 -- "$1" | cut -d' ' -f1; fi
}

SCHEMA="" TABLE=""
set_target() {   # set_target SCHEMA TABLE
  SCHEMA="$1" TABLE="$2"
  valid_ident "$SCHEMA" && valid_ident "$TABLE" || die "not a usable schema or table name: '$SCHEMA'.'$TABLE'"
}

# check_table: the table exists, is a plain base table, has no partition definitions, is not managed.
check_table() {
  local info nparts managed
  info="$(mysql_q "SELECT TABLE_TYPE FROM information_schema.TABLES WHERE TABLE_SCHEMA = '$SCHEMA' AND TABLE_NAME = '$TABLE'")" \
    || die "cannot query the server (connection options?)"
  [[ -n "$info" ]] || die "table not found: $SCHEMA.$TABLE (or the account has no privilege on it)"
  [[ "$info" == "BASE TABLE" ]] || die "$SCHEMA.$TABLE is a $info, not a base table"
  nparts="$(mysql_q "SELECT COUNT(*) FROM information_schema.PARTITIONS
                      WHERE TABLE_SCHEMA = '$SCHEMA' AND TABLE_NAME = '$TABLE' AND PARTITION_NAME IS NOT NULL")"
  (( nparts == 0 )) || die "$SCHEMA.$TABLE still has $nparts partition definition(s): this tool dumps the standalone archive tables that retention leaves behind, never a partitioned table or a partition still attached to one"
  managed="$(mysql_q "SELECT COUNT(*) FROM partman.part_config WHERE table_schema = '$SCHEMA' AND table_name = '$TABLE'" 2>/dev/null || echo 0)"
  (( managed == 0 )) || die "$SCHEMA.$TABLE is managed by partman (partman.part_config): it is a live table, not an archive"
}
count_rows() { mysql_q "SELECT COUNT(*) FROM $(qi "$SCHEMA").$(qi "$TABLE")"; }

# meta_get FILE KEY
meta_get() { sed -n "s/^$2=//p" "$1" | head -n 1; }

# verify_dump DUMPFILE: every check, read-only. Sets VERIFIED_ROWS. Dies on the first failure.
verify_dump() {
  local file="$1" dir base sums meta rec_rows scan dump_rows last live
  [[ -f "$file" ]] || die "dump not found: $file"
  dir="$(cd "$(dirname "$file")" && pwd)"; base="$(basename "$file")"
  sums="$dir/$base.sha256"; meta="$dir/$base.meta"
  [[ -f "$sums" ]] || die "checksum file missing: $sums"
  [[ -f "$meta" ]] || die "metadata file missing: $meta"
  (cd "$dir" && { sha256sum -c --quiet -- "$base.sha256" 2>/dev/null || shasum -a 256 -c -- "$base.sha256" >/dev/null 2>&1; }) \
    || die "CHECKSUM MISMATCH: $file does not match $sums; the dump is damaged, the table is kept"
  [[ "$(meta_get "$meta" table)" == "$SCHEMA.$TABLE" ]] \
    || die "the dump belongs to '$(meta_get "$meta" table)', not $SCHEMA.$TABLE"
  rec_rows="$(meta_get "$meta" rows)"
  [[ "$rec_rows" =~ ^[0-9]+$ ]] || die "no row count in $meta"
  scan="$(read_cmd "$file" | awk '/^INSERT INTO /{n++} {last=$0} END{print n+0 "|" last}')" \
    || die "the dump cannot be read back (corrupt compression?): $file"
  dump_rows="${scan%%|*}"; last="${scan#*|}"
  [[ "$last" == "-- Dump completed"* ]] || die "the dump is truncated (no completion line): $file"
  [[ "$dump_rows" == "$rec_rows" ]] \
    || die "ROW COUNT MISMATCH: the dump holds $dump_rows row(s), $meta records $rec_rows; the table is kept"
  live="$(count_rows)"
  [[ "$live" == "$rec_rows" ]] \
    || die "ROW COUNT MISMATCH: $SCHEMA.$TABLE holds $live row(s) now, the dump has $rec_rows (the table changed); the table is kept"
  VERIFIED_ROWS="$rec_rows"
}

drop_table() {
  mysql_q "DROP TABLE $(qi "$SCHEMA").$(qi "$TABLE")" || die "DROP TABLE failed; the dump is kept"
  echo "$PROG: dropped $SCHEMA.$TABLE"
}

umask 077
VERIFIED_ROWS=0

if [[ -n "$VERIFY" ]]; then
  # The table comes from the metadata next to the dump.
  [[ -f "$VERIFY.meta" ]] || die "metadata file missing: $VERIFY.meta"
  full="$(meta_get "$VERIFY.meta" table)"
  [[ "$full" == *.* ]] || die "no table name in $VERIFY.meta"
  set_target "${full%%.*}" "${full#*.}"
  check_table
  verify_dump "$VERIFY"
  echo "$PROG: verified $VERIFY: $VERIFIED_ROWS row(s), checksum ok, table $SCHEMA.$TABLE matches"
  if (( DROP )); then
    if (( DRYRUN )); then echo "$PROG: dry run: would drop $SCHEMA.$TABLE"; else drop_table; fi
  fi
  exit 0
fi

[[ "$TARGET" == *.* ]] || usage_error "the table must be given as SCHEMA.TABLE"
set_target "${TARGET%%.*}" "${TARGET#*.}"
check_table
ROWS="$(count_rows)"

TS="$(date -u +%Y%m%dT%H%M%SZ)"
case "$COMPRESS" in gzip) EXT=".gz" ;; zstd) EXT=".zst" ;; none) EXT="" ;; esac
BASE="$SCHEMA.$TABLE.$TS.sql$EXT"
FILE="$OUTDIR/$BASE"

if (( DRYRUN )); then
  echo "$PROG: dry run: $SCHEMA.$TABLE is a standalone table with $ROWS row(s)"
  echo "$PROG: dry run: would write $FILE, $FILE.sha256 and $FILE.meta"
  echo "$PROG: dry run: would verify the checksum, the row count and the table"
  if (( DROP )); then echo "$PROG: dry run: would then drop $SCHEMA.$TABLE"; fi
  exit 0
fi

mkdir -p -- "$OUTDIR"
[[ -w "$OUTDIR" ]] || die "output directory not writable: $OUTDIR"
[[ ! -e "$FILE" ]] || die "refusing to overwrite $FILE"

DUMPCONN=(${CONN[@]+"${CONN[@]}"})
PARTIAL="$FILE.partial"
trap 'rm -f -- "$PARTIAL"' EXIT
# --set-gtid-purged is a MySQL option; the MariaDB dump tool rejects it.
GTIDOPT=(--set-gtid-purged=OFF)
# Read the version first: with pipefail, grep -q in a pipe can fail the pipeline by closing it early (SC2337).
if grep -qi mariadb <<< "$("$MYSQLDUMP_BIN" --version 2>/dev/null || true)"; then GTIDOPT=(); fi
"$MYSQLDUMP_BIN" ${DUMPCONN[@]+"${DUMPCONN[@]}"} --single-transaction --skip-extended-insert --no-tablespaces \
    ${GTIDOPT[@]+"${GTIDOPT[@]}"} --skip-triggers --default-character-set=utf8mb4 "$SCHEMA" "$TABLE" \
  | compress_cmd > "$PARTIAL" || die "mysqldump failed; nothing was dropped"
mv -- "$PARTIAL" "$FILE"
OUTDIR_ABS="$(cd "$OUTDIR" && pwd)"
SUM="$(sha256_of "$FILE")"
printf '%s  %s\n' "$SUM" "$BASE" > "$FILE.sha256"
{
  echo "table=$SCHEMA.$TABLE"
  echo "rows=$ROWS"
  echo "sha256=$SUM"
  echo "created=$TS"
  echo "server=$(mysql_q 'SELECT VERSION()')"
  echo "dump=$BASE"
} > "$FILE.meta"
echo "$PROG: wrote $OUTDIR_ABS/$BASE ($ROWS row(s))"

verify_dump "$FILE"
echo "$PROG: verified: checksum ok, $VERIFIED_ROWS row(s) in the dump and in the table"
if (( DROP )); then
  drop_table
else
  echo "$PROG: table kept (use --drop, or --verify $FILE --drop, to drop it)"
fi
