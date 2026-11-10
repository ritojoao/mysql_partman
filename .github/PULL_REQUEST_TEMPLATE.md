## What and why

<!-- One subject per pull request. Say what changes and why. -->

## Checklist

- [ ] Tests added: a test file for a feature, a test that fails without the fix for a bug.
- [ ] `tests/lint.sh` passes.
- [ ] `tests/run.sh` is green on the matrix (or the images you could run are listed below).
- [ ] `./build.sh` run and the `dist/` file committed with the source change.
- [ ] `CHANGELOG.md` has a line for the change.
- [ ] `docs/mysql_partman.md` and other affected docs updated in this pull request.
- [ ] If a table changed: update script in `updates/`, a guard against the old layout, and a case in `tests/shell/test-upgrade.sh`.
- [ ] No DEFINER clause, no `SET GLOBAL`, nothing that needs SUPER in `sql/`.
- [ ] Rebased on `main`.

## Tested on

<!-- Images or servers, for example mysql:8.4. -->
