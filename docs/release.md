# Releasing mysql_partman

V is the new version and P the previous released one. Run every step from the repository root.

## Checklist

1. Bump `VERSION` to V.
2. Write the update script `updates/mysql_partman--P--V.sql`. It must refuse to run twice: a procedure `_guard`,
   run with `CALL _guard();`, that raises `SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: update P--V already
   applied'` (copy the form of the previous script). A comment that names the message does not count:
   `bin/check-update-guard.sh` (called by `tests/lint.sh` and `bin/release-check.sh`) strips the SQL comments first.
   When no table changes, ship a placeholder whose only statement is `DO 0;`; it needs no guard.
3. Add the guard check for `P--V` to `sql/guards.sql`, so that the install file refuses the old layout.
4. Update `tests/test-install.sql`: the version string `'V'` and the routine count.
5. Copy the previous dist into `tests/fixtures/` as `mysql_partman--P.sql`. Only do this when P was actually
   released.
6. Extend `tests/shell/test-upgrade.sh` and `tests/shell/test-upgrade-functional.sh` with the fixture of P and
   the update `P--V`.
7. Run `tests/run.sh` on all images.
8. Finish `CHANGELOG.md`: the `## V` heading, without `(unreleased)`, with the release date as `(YYYY-MM-DD)`.
9. Run `bin/release-check.sh --final`. It checks the files above, builds the dist, and requires a clean git work
   tree and no tag `vV` on another commit. Commit the rebuilt `dist/mysql_partman--V.sql` first if it changed.
10. Tag `vV`, signed if possible: `git tag -s vV -m "vV"` (or `git tag -a vV -m "vV"`).
11. Push the tag: `git push origin vV`. The workflow `.github/workflows/release.yml` runs only on a pushed tag
    `v*`: it repeats the check, builds the dist and creates the GitHub release with the CHANGELOG section of V
    and three files attached, built by `bin/make-release-bundle.sh` (see below): the tarball
    `mysql_partman-V.tar.gz`, the dist file `mysql_partman--V.sql` and `SHA256SUMS`.

## The release bundle

`bin/make-release-bundle.sh V OUTDIR` (after `./build.sh`) writes three files to `OUTDIR`, and the workflow attaches
them to the release:

| file | content |
|---|---|
| `mysql_partman-V.tar.gz` | under `mysql_partman-V/`: `dist/mysql_partman--V.sql`, `updates/`, `bin/` (installer and upgrade scripts), `README.md`, `CHANGELOG.md` and `docs/`: what a user needs to install and to upgrade |
| `mysql_partman--V.sql` | the dist file on its own |
| `SHA256SUMS` | SHA-256 of the two files above |

The tarball is reproducible: sorted file list, owner 0:0, one fixed time (`SOURCE_DATE_EPOCH`, else the HEAD commit
time) and no name or time in the gzip header, so the same commit gives the same bytes. There is no signature; the
checksum only detects a damaged or swapped download when `SHA256SUMS` comes from the release page of the same tag.
To verify a download, put the files in one directory and run:

```bash
sha256sum -c SHA256SUMS            # on macOS: shasum -a 256 -c SHA256SUMS
```

Both lines must say `OK` (add `--ignore-missing` when you downloaded only one of the two files).

`bin/release-check.sh` without `--final` runs the same checks on a work in progress (it skips the
`(unreleased)`, clean tree and tag checks). It runs `./build.sh`, which rewrites `dist/`.

## Never

- Never edit an update script that was released. Write a new one for the next version.
- Never reuse a version number, and never move or delete a pushed tag.

## First public release (owner decisions)

- Which license applies? No license has been chosen yet; until one is, all rights are reserved. Reference it here
  and in the README once chosen.
- When does the repository become public? Versions 0.1.0 to 0.8.0 are tagged and have GitHub releases, made
  while the repository was still private.
