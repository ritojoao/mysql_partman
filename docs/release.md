# Releasing mysql_partman

V is the new version and P the previous released one. Run every step from the repository root.

## Checklist

1. Bump `VERSION` to V.
2. Write the update script `updates/mysql_partman--P--V.sql`. It must refuse to run twice, with a message that
   names `P--V` ("partman: update P--V already applied"). When no table changes, ship a placeholder.
3. Add the guard check for `P--V` to `sql/guards.sql`, so that the install file refuses the old layout.
4. Update `tests/test-install.sql`: the version string `'V'` and the routine count.
5. Copy the previous dist into `tests/fixtures/` as `mysql_partman--P.sql`. Only do this when P was actually
   released.
6. Extend `tests/shell/test-upgrade.sh` and `tests/shell/test-upgrade-functional.sh` with the fixture of P and
   the update `P--V`.
7. Run `tests/run.sh` on all images.
8. Finish `CHANGELOG.md`: the `## V` heading, without `(unreleased)`.
9. Run `bin/release-check.sh --final`. It checks the files above, builds the dist, and requires a clean git work
   tree and no tag `vV` yet. Commit the rebuilt `dist/mysql_partman--V.sql` first if it changed.
10. Tag `vV`, signed if possible: `git tag -s vV -m "vV"` (or `git tag -a vV -m "vV"`).
11. Push the tag: `git push origin vV`. The workflow `.github/workflows/release.yml` runs only on a pushed tag
    `v*`: it repeats the check, builds the dist and creates the GitHub release with the CHANGELOG section of V
    and `dist/mysql_partman--*.sql` attached.

`bin/release-check.sh` without `--final` runs the same checks on a work in progress (it skips the
`(unreleased)`, clean tree and tag checks). It runs `./build.sh`, which rewrites `dist/`.

## Never

- Never edit an update script that was released. Write a new one for the next version.
- Never reuse a version number, and never move or delete a pushed tag.

## First public release (owner decisions)

- Which license applies? (License: TO BE DECIDED, reference it here and in the README once chosen.)
- Which past versions get tags? No tag exists today, and the README says 0.4.0 was the last release. Tag 0.2.0
  to 0.6.0 retroactively, tag only 0.7.0, or something else?
- What is the repository visibility when the first release is published, and is a release attached to a private
  repository wanted at all?
