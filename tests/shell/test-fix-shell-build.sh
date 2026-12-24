#!/usr/bin/env bash
# The release bundle carries LICENSE and NOTICE, build.sh refuses a table file that it would leave out, and the
# warning of run-local.sh says what the shell tests drop. Works on copies; needs no server.
# Usage: test-fix-shell-build.sh <container>   (unused)
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
TW="$(mktemp -d)"
trap 'rm -rf "$TW"' EXIT
export TW

tap_plan 6

mkdir -p "$TW/tree" "$TW/bin"
cp -R "$ROOT/build.sh" "$ROOT/VERSION" "$ROOT/sql" "$ROOT/bin" "$ROOT/updates" "$ROOT/docs" "$ROOT/README.md" \
  "$ROOT/CHANGELOG.md" "$ROOT/LICENSE" "$ROOT/NOTICE" "$TW/tree/"
"$TW/tree/build.sh" >/dev/null 2>&1 && pass "the copy builds" || fail "the copy builds"

# a stub tar keeps the list of files (the real script needs GNU tar)
cat > "$TW/bin/tar" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in --files-from=*) cp "${a#*=}" "$TW/list" ;; esac; done
STUB
chmod +x "$TW/bin/tar"
PATH="$TW/bin:$PATH" "$TW/tree/bin/make-release-bundle.sh" "$(tr -d '[:space:]' < "$ROOT/VERSION")" "$TW/out" >/dev/null 2>&1
eq "the bundle has LICENSE and NOTICE" "$(grep -cxE 'LICENSE|NOTICE' "$TW/list" 2>/dev/null)" 2

echo 'CREATE TABLE IF NOT EXISTS zz_new (id INT);' > "$TW/tree/sql/tables/zz_new.sql"
out=$("$TW/tree/build.sh" 2>&1) && rc=0 || rc=$?
eq "build.sh fails on an unlisted table file" "$rc" 1
[[ "$out" == *"sql/tables/zz_new.sql"*"build.sh"* ]] && pass "and names it" || fail "and names it" "$out"

# MPM_CLIENT=false: run-local.sh stops at "cannot connect", after the warning
out=$(env -u MPM_HOST MPM_CLIENT=false bash "$ROOT/tests/run-local.sh" -h 127.0.0.1 -P 1 2>&1) && rc=0 || rc=$?
eq "run-local.sh stops without a server" "$rc" 1
if [[ "$out" == *"partman, u, tup"* && "$out" == *"SET GLOBAL"* && "$out" == *"disposable"* ]]; then
  pass "its warning names the schemas the shell tests drop"
else fail "its warning names the schemas the shell tests drop" "$out"; fi
tap_finish
