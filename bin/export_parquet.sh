#!/usr/bin/env bash
# export_parquet.sh: write an archived partition as a Parquet file (client side) and register it in the manifest.
#
# The table to export is the standalone archive table that retention leaves behind with retention_keep_table = 1
# (<table>_<partition>, in the same schema or in retention_schema). The server never writes Parquet (Aurora
# MySQL only writes CSV or TEXT), so the file is made by DuckDB, which reads the table through its mysql extension.
#
#   export_parquet.sh [options] --table SCHEMA.TABLE --partition NAME --target TARGET
#
# What it does, in order:
#   1. checks the arguments and that duckdb and the mysql client are on the PATH;
#   2. DuckDB: ATTACH the server (TYPE mysql) and COPY (SELECT * FROM <archive table>) TO
#      '<target>/<schema>.<table>_<partition>.parquet' (FORMAT parquet, COMPRESSION zstd), where <schema> is the
#      schema of --table, so same-named tables of two schemas do not replace each other's file;
#   3. DuckDB again: counts the rows of the file it just wrote;
#   4. mysql: CALL partman.record_export(table, partition, '{"target": ..., "format": "parquet", "rows": N}'),
#      which compares N with COUNT(*) of the archive table and sets the manifest row to verified or failed.
# The script never drops anything. Dropping the archive table is the job of export_warm_retention or of you.
#
# Connection: never a password on the command line. Put the credentials in an option file
# (--defaults-file, mode 600, [client] user/password/host/port) or use the MYSQL_PWD environment variable;
# --host, --port and --user override the file. For DuckDB the connection string is written to a private
# temporary file (mode 600) that is removed on exit, not passed as an argument.
# S3 targets use the AWS credentials of the environment (DuckDB httpfs, CREATE SECRET ... PROVIDER credential_chain:
# AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, AWS_SESSION_TOKEN, AWS_REGION, AWS_PROFILE or an instance role).
# Without credentials DuckDB fails at once and nothing is recorded.
#
# Verified against DuckDB 2.0.0 (extension mysql) with mysql:8.4 and mariadb:11.4: the same connection string
# (host= port= user= passwd= database=) works for both; DuckDB exits non-zero on SQL errors read from stdin.
# Note: a recent mariadb client verifies the server certificate by default; with a self-signed server certificate
# the final CALL then fails with a TLS error (the file is kept): fix the certificate, or point MYSQL at a wrapper that
# adds --skip-ssl-verify-server-cert (or put the CA in the option file).
set -euo pipefail

PROG=export_parquet
MYSQL_BIN="${MYSQL:-mysql}"
DUCKDB_BIN="${DUCKDB:-duckdb}"

usage() {
  cat <<'USAGE'
usage: export_parquet.sh [options] --table SCHEMA.TABLE --partition NAME --target TARGET

  --table SCHEMA.TABLE   the managed (parent) table
  --partition NAME       partition name; the archive table is <table>_<partition>
  --archive-schema NAME  schema of the archive table (default: the schema of --table; set it when
                         retention_schema is used)
  --target TARGET        s3://bucket/prefix or a local directory; the file is <schema>.<table>_<partition>.parquet
  --defaults-file FILE   mysql option file with the credentials ([client]); read first
  --host HOST, --port N, --user USER
                         connection (the password comes from the option file or MYSQL_PWD)
  --dry-run              print the plan, run nothing (no network, no server)
  -h, --help

Environment: MYSQL and DUCKDB name the client binaries (default mysql, duckdb).
Exit status: 0 done, 1 an error or a failed check, 2 usage, 3 duckdb not found, 4 mysql client not found.
USAGE
}

die() { echo "$PROG: $*" >&2; exit 1; }
usage_error() { echo "$PROG: $*" >&2; usage >&2; exit 2; }

DEFAULTS="" HOST="" PORT="" USER_NAME="" TABLE="" PARTITION="" ARCHIVE_SCHEMA="" TARGET="" DRYRUN=0
while [[ $# -gt 0 ]]; do
  opt="$1"; val=""
  if [[ "$opt" == --*=* ]]; then val="${opt#*=}"; opt="${opt%%=*}"; has_val=1; else has_val=0; fi
  need() { if (( has_val )); then return; fi; [[ $# -ge 2 ]] || usage_error "$opt needs a value"; val="$2"; SHIFT=2; }
  SHIFT=1
  case "$opt" in
    --defaults-file)  need "$@"; DEFAULTS="$val" ;;
    --host)           need "$@"; HOST="$val" ;;
    --port)           need "$@"; PORT="$val" ;;
    --user)           need "$@"; USER_NAME="$val" ;;
    --table)          need "$@"; TABLE="$val" ;;
    --partition)      need "$@"; PARTITION="$val" ;;
    --archive-schema) need "$@"; ARCHIVE_SCHEMA="$val" ;;
    --target)         need "$@"; TARGET="$val" ;;
    --dry-run)        (( has_val )) && usage_error "$opt takes no value"; DRYRUN=1 ;;
    -h|--help)        usage; exit 0 ;;
    --password|--password=*|-p*) usage_error "a password on the command line is not accepted: use --defaults-file or MYSQL_PWD" ;;
    -*)               usage_error "unknown option: $opt" ;;
    *)                usage_error "unexpected argument: $opt" ;;
  esac
  if (( has_val )); then SHIFT=1; fi
  shift "$SHIFT"
done

[[ -n "$TABLE" ]] || usage_error "give --table SCHEMA.TABLE"
[[ -n "$PARTITION" ]] || usage_error "give --partition NAME"
[[ -n "$TARGET" ]] || usage_error "give --target"
[[ "$TABLE" == *.* ]] || usage_error "--table must be SCHEMA.TABLE"
[[ -z "$PORT" || "$PORT" =~ ^[0-9]+$ ]] || usage_error "--port must be a number"
[[ -z "$DEFAULTS" || -f "$DEFAULTS" ]] || die "defaults file not found: $DEFAULTS"

# Identifiers: no quotes, backslash, control characters or leading dash, 1 to 64 characters.
valid_ident() {
  local s="$1"
  [[ -n "$s" && ${#s} -le 64 && "$s" != -* && "$s" != *[\'\"\`\\]* && "$s" != *[[:cntrl:]]* ]]
}
SCHEMA="${TABLE%%.*}" TNAME="${TABLE#*.}"
valid_ident "$SCHEMA" && valid_ident "$TNAME" || usage_error "invalid --table: $TABLE"
valid_ident "$PARTITION" || usage_error "invalid --partition: $PARTITION"
[[ -z "$ARCHIVE_SCHEMA" ]] || valid_ident "$ARCHIVE_SCHEMA" || usage_error "invalid --archive-schema"
[[ -n "$ARCHIVE_SCHEMA" ]] || ARCHIVE_SCHEMA="$SCHEMA"
# The target ends up inside SQL strings and JSON: no quotes, backslash or control characters.
[[ "$TARGET" != *[\'\"\\]* && "$TARGET" != *[[:cntrl:]]* ]] || usage_error "invalid --target: quotes, backslash and control characters are not accepted"

ARCHIVE_TABLE="${TNAME}_${PARTITION}"
if (( ${#ARCHIVE_TABLE} > 64 )); then
  die "archive table name is longer than 64 characters (${#ARCHIVE_TABLE}); retention shortens it (see docs/mysql_partman.md, Retention): export that table by hand"
fi
valid_ident "$ARCHIVE_TABLE" || usage_error "invalid archive table name: $ARCHIVE_TABLE"

IS_S3=0
case "$TARGET" in
  s3://*) IS_S3=1 ;;
  s3-*://*|file://*) usage_error "--target is s3://bucket/prefix or a local directory" ;;
esac
OUT_URI="${TARGET%/}/${SCHEMA}.${ARCHIVE_TABLE}.parquet"

if (( DRYRUN )); then
  echo "dry run: nothing is executed"
  echo "source table:  \`$ARCHIVE_SCHEMA\`.\`$ARCHIVE_TABLE\` (parent \`$SCHEMA\`.\`$TNAME\`, partition $PARTITION)"
  echo "output file:   $OUT_URI"
  echo "duckdb:        $DUCKDB_BIN ($(command -v "$DUCKDB_BIN" >/dev/null 2>&1 && echo found || echo 'not found'))"
  echo "mysql client:  $MYSQL_BIN ($(command -v "$MYSQL_BIN" >/dev/null 2>&1 && echo found || echo 'not found'))"
  echo "step 1: duckdb: ATTACH server (TYPE mysql); COPY (SELECT * FROM \`$ARCHIVE_SCHEMA\`.\`$ARCHIVE_TABLE\`) TO '$OUT_URI' (FORMAT parquet, COMPRESSION zstd)"
  echo "step 2: duckdb: SELECT count(*) FROM read_parquet('$OUT_URI')"
  echo "step 3: mysql:  CALL partman.record_export('$SCHEMA.$TNAME', '$PARTITION', '{\"target\": \"$OUT_URI\", \"format\": \"parquet\", \"rows\": <rows>}')"
  exit 0
fi

command -v "$DUCKDB_BIN" >/dev/null 2>&1 || { echo "$PROG: duckdb not found on the PATH (install DuckDB or set DUCKDB)" >&2; exit 3; }
command -v "$MYSQL_BIN" >/dev/null 2>&1 || { echo "$PROG: mysql client not found on the PATH (install it or set MYSQL)" >&2; exit 4; }

# Connection arguments for the mysql client; --defaults-file has to come first.
CONN=()
[[ -z "$DEFAULTS" ]] || CONN+=("--defaults-file=$DEFAULTS")
[[ -z "$HOST" ]] || CONN+=("--host=$HOST")
[[ -z "$PORT" ]] || CONN+=("--port=$PORT")
[[ -z "$USER_NAME" ]] || CONN+=("--user=$USER_NAME")

# Values for the DuckDB connection string: command line, else the [client] group of the option file, else defaults.
cnf_get() { # key
  [[ -n "$DEFAULTS" ]] || return 0
  awk -v k="$1" '
    /^[[:space:]]*\[/ { grp = ($0 ~ /^[[:space:]]*\[client\]/); next }
    grp && $0 ~ ("^[[:space:]]*" k "[[:space:]]*=") { sub(/^[^=]*=[[:space:]]*/, ""); sub(/\r$/, ""); gsub(/^["\x27]|["\x27]$/, ""); v = $0 }
    END { if (v != "") print v }' "$DEFAULTS"
}
D_HOST="${HOST:-$(cnf_get host)}"; D_HOST="${D_HOST:-127.0.0.1}"
D_PORT="${PORT:-$(cnf_get port)}"; D_PORT="${D_PORT:-3306}"
D_USER="${USER_NAME:-$(cnf_get user)}"; D_USER="${D_USER:-root}"
D_PASS="${MYSQL_PWD:-$(cnf_get password)}"

# Value of the DuckDB connection string, a space-separated key=value list: one that is empty or has a blank, a double
# quote or a backslash goes in double quotes, with \ before each double quote and backslash.
dsnq() {
  local s="$1" bs='\' dq='"' out="" c i
  if [[ -n "$s" && "$s" != *[[:space:]\"\\]* ]]; then printf '%s' "$s"; return 0; fi
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    if [[ "$c" == "$bs" || "$c" == "$dq" ]]; then out+="$bs"; fi
    out+="$c"
  done
  printf '"%s"' "$out"
}
# DuckDB output without the password: DuckDB may quote the statement or the connection string in an error.
redact() { # file
  local text secret
  text="$(cat "$1")"
  if [[ -n "$D_PASS" ]]; then
    secret="$(dsnq "$D_PASS")"
    # as in the statement (quotes doubled), as in the connection string, and as it is
    for secret in "$(sqlesc "$secret")" "$secret" "$D_PASS"; do
      text="${text//"$secret"/***}"
    done
  fi
  sed -e 's/passwd=.*/passwd=***/' <<< "$text"
}
# DuckDB string literal. The quote is in a variable: Bash 3.2 keeps the backslashes of \' in a replacement.
sqlesc() { local q="'"; printf '%s' "${1//$q/$q$q}"; }
sqlq() { printf "'%s'" "$(sqlesc "$1")"; }

umask 077
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

S3_SETUP=""
if (( IS_S3 )); then S3_SETUP="INSTALL httpfs; LOAD httpfs; CREATE SECRET (TYPE s3, PROVIDER credential_chain);"; fi

{
  echo "INSTALL mysql; LOAD mysql;"
  [[ -z "$S3_SETUP" ]] || echo "$S3_SETUP"
  printf 'ATTACH %s AS src (TYPE mysql, READ_ONLY);\n' "$(sqlq "host=$(dsnq "$D_HOST") port=$(dsnq "$D_PORT") user=$(dsnq "$D_USER") passwd=$(dsnq "$D_PASS") database=$(dsnq "$ARCHIVE_SCHEMA")")"
  printf 'COPY (SELECT * FROM src.%s.%s) TO %s (FORMAT parquet, COMPRESSION zstd);\n' \
    "\"$ARCHIVE_SCHEMA\"" "\"$ARCHIVE_TABLE\"" "$(sqlq "$OUT_URI")"
} > "$WORK/copy.sql"

(( IS_S3 )) || mkdir -p "$TARGET"
"$DUCKDB_BIN" < "$WORK/copy.sql" > "$WORK/copy.out" 2>&1 || { redact "$WORK/copy.out" >&2; die "duckdb could not write $OUT_URI"; }

{
  [[ -z "$S3_SETUP" ]] || echo "$S3_SETUP"
  printf 'SELECT count(*) FROM read_parquet(%s);\n' "$(sqlq "$OUT_URI")"
} > "$WORK/count.sql"
"$DUCKDB_BIN" -csv -noheader < "$WORK/count.sql" > "$WORK/count.out" 2> "$WORK/count.err" || { redact "$WORK/count.err" >&2; die "duckdb could not read back $OUT_URI"; }
ROWS="$(tail -n 1 "$WORK/count.out" | tr -d '[:space:]')"
[[ "$ROWS" =~ ^[0-9]+$ ]] || die "could not read the row count of $OUT_URI (got: $ROWS)"
echo "$PROG: wrote $OUT_URI ($ROWS rows)"

OPTS="{\"target\": \"$OUT_URI\", \"format\": \"parquet\", \"rows\": $ROWS}"
CALL="CALL partman.record_export('$SCHEMA.$TNAME', '$PARTITION', '$OPTS')"
"$MYSQL_BIN" ${CONN[@]+"${CONN[@]}"} --batch --skip-column-names -e "$CALL" || die "record_export failed; the file $OUT_URI was written, check partman.part_export and run the call again"
echo "$PROG: recorded in partman.part_export (check status = verified)"
