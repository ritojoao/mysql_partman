#!/usr/bin/env bash
# Checks that a release is consistent, without a database.
#   bin/release-check.sh [--final]
# V is read from VERSION; P is the newest tests/fixtures/mysql_partman--*.sql (sort -V).
# --final also requires: no "(unreleased)" in CHANGELOG, a clean git work tree, and no tag vV
# on another commit.
# Runs ./build.sh, which rewrites dist/; restore it with `git checkout -- dist/` if you do not want the change.
set -euo pipefail

FINAL=0
case "${1:-}" in
  "") ;;
  --final) FINAL=1 ;;
  *) echo "usage: release-check.sh [--final]" >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."

FAILED=0
ok() { echo "ok: $*"; }
fail() { echo "FAIL: $*"; FAILED=1; }

V="$(tr -d '[:space:]' < VERSION)"
P="$(ls tests/fixtures/mysql_partman--*.sql 2>/dev/null | sed -E 's#.*/mysql_partman--(.*)\.sql#\1#' | sort -V | tail -n 1)"
if [[ -z "$P" ]]; then
  echo "FAIL: no fixture in tests/fixtures/ to take the previous version from"
  exit 1
fi
echo "version $V, previous $P"

# CHANGELOG heading
if grep -Eq "^## ${V//./\\.}( |$)" CHANGELOG.md; then
  ok "CHANGELOG.md has a '## $V' heading"
else
  fail "CHANGELOG.md has no '## $V' heading"
fi
if [[ $FINAL -eq 1 ]]; then
  if grep -Eq "^## ${V//./\\.} .*\(unreleased\)" CHANGELOG.md; then
    fail "CHANGELOG.md still says (unreleased) for $V"
  else
    ok "CHANGELOG.md does not say (unreleased)"
  fi
fi

# Update script and its guard (bin/check-update-guard.sh)
UPD="updates/mysql_partman--$P--$V.sql"
if [[ -f "$UPD" ]]; then
  ok "$UPD exists"
  # Comments are stripped first, so a comment that names the guard does not count; a DO 0; placeholder passes.
  if GUARD_MSG="$(bash bin/check-update-guard.sh "$UPD")"; then
    ok "$UPD has the 'already applied' guard for $P--$V (or is a DO 0; placeholder)"
  else
    fail "$GUARD_MSG"
  fi
else
  fail "$UPD is missing"
fi

# sql/guards.sql
if grep -Fq "$P--$V" sql/guards.sql; then
  ok "sql/guards.sql mentions $P--$V"
else
  fail "sql/guards.sql does not mention $P--$V"
fi

# tests/test-install.sql
if grep -Fq "'$V'" tests/test-install.sql; then
  ok "tests/test-install.sql contains '$V'"
else
  fail "tests/test-install.sql does not contain '$V'"
fi

# tests/shell/test-upgrade.sh
if grep -Fq "mysql_partman--$P.sql" tests/shell/test-upgrade.sh; then
  ok "tests/shell/test-upgrade.sh references the fixture of $P"
else
  fail "tests/shell/test-upgrade.sh does not reference tests/fixtures/mysql_partman--$P.sql"
fi
if grep -Fq "mysql_partman--$P--$V.sql" tests/shell/test-upgrade.sh; then
  ok "tests/shell/test-upgrade.sh references the update $P--$V"
else
  fail "tests/shell/test-upgrade.sh does not reference updates/mysql_partman--$P--$V.sql"
fi

# build
if ./build.sh >/dev/null; then
  OUT="dist/mysql_partman--$V.sql"
  if [[ -f "$OUT" ]]; then
    ok "build.sh produced $OUT"
    if grep -Fq '@VERSION@' "$OUT"; then
      fail "$OUT still contains @VERSION@"
    else
      ok "$OUT has no @VERSION@"
    fi
  else
    fail "build.sh did not produce $OUT"
  fi
else
  fail "build.sh failed"
fi

# git state, final only
if [[ $FINAL -eq 1 ]]; then
  if [[ -z "$(git status --porcelain)" ]]; then
    ok "git work tree is clean"
  else
    fail "git work tree is not clean"
  fi
  if git rev-parse -q --verify "refs/tags/v$V" >/dev/null; then
    # The release workflow runs on the pushed tag: there the tag exists and must be this commit.
    if [[ "$(git rev-parse "refs/tags/v$V^{commit}")" == "$(git rev-parse HEAD)" ]]; then
      ok "tag v$V points at HEAD"
    else
      fail "tag v$V already exists on another commit"
    fi
  else
    ok "tag v$V does not exist yet"
  fi
fi

if [[ $FAILED -ne 0 ]]; then
  echo "release-check: FAILED"
  exit 1
fi
echo "release-check: all checks passed"
