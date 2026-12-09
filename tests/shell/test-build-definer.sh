#!/usr/bin/env bash
# build.sh --definer refuses an account that would break sed or the generated SQL, before writing anything.
# Needs no server. Only refusals are run here: an accepted account rebuilds dist/ (test-least-privilege covers it).
# Usage: test-build-definer.sh <container>   (unused)
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"

# refused desc ARG: build.sh --definer ARG exits 2 and names --definer.
refused() {
  local out rc=0
  out=$("$ROOT/build.sh" --definer "$2" 2>&1) || rc=$?
  if (( rc == 2 )) && grep -q -- '--definer must be user@host' <<< "$out"; then pass "$1"
  else fail "$1" "exit $rc" "$out"; fi
}

tap_plan 10
before=$(cksum < "$ROOT/dist/mysql_partman--$(tr -d '[:space:]' < "$ROOT/VERSION").sql")
refused "ampersand in the user" 'a&b@h'
refused "slash in the host" 'u@h/x'
refused "backtick in the user" 'a`b@h'
refused "backslash in the user" 'a\b@h'
refused "quote in the host" "u@h'x"
refused "no host" 'owner'
refused "space" 'a b@h'
# --definer without its value is a usage error: exit 2 and one line on stderr.
rc=0; out=$("$ROOT/build.sh" --definer 2>&1) || rc=$?
if (( rc == 2 )) && [[ "$out" == *"--definer needs user@host"* && "$(wc -l <<< "$out" | tr -d ' ')" == 1 ]]; then pass "--definer without a value exits 2"
else fail "--definer without a value exits 2" "exit $rc" "$out"; fi
# An empty value is treated like a missing one.
rc=0; out=$("$ROOT/build.sh" --definer '' 2>&1) || rc=$?
if (( rc == 2 )) && [[ "$out" == *"--definer needs user@host"* && "$(wc -l <<< "$out" | tr -d ' ')" == 1 ]]; then pass "--definer with an empty value exits 2"
else fail "--definer with an empty value exits 2" "exit $rc" "$out"; fi
after=$(cksum < "$ROOT/dist/mysql_partman--$(tr -d '[:space:]' < "$ROOT/VERSION").sql")
eq "dist/ untouched" "$after" "$before"
tap_finish
