#!/usr/bin/env bash
# test-cold-update.sh must run its checks on a checkout without tags (a shallow clone, as in CI): it is run here with
# a git that always fails, and no check may be skipped.
# Drops and reinstalls schema partman; leaves a fresh install of the current version.
# Usage: test-fix-shell-cold-fixture.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-shell-cold-fixture.sh <container>}"
source "$(dirname "$0")/../lib.sh"
TW="$(mktemp -d)"
trap 'rm -rf "$TW"' EXIT
printf '#!/usr/bin/env bash\nexit 128\n' > "$TW/git"
cp "$TW/git" "$TW/git.exe"
chmod +x "$TW/git" "$TW/git.exe"

tap_plan 2
out=$(env -u MPM_DIST_100 PATH="$TW:$PATH" bash "$MPM_TESTS_DIR/shell/test-cold-update.sh" "$C" 2>&1)
eq "no check is skipped" "$(grep -c '# SKIP' <<< "$out")" 0
eq "all 44 checks pass" "$(grep -c '^ok ' <<< "$out"):$(grep -c '^not ok ' <<< "$out")" "44:0"
tap_finish
