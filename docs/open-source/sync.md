# How the public repository is kept current

Yab is developed in a private repository. The public repository receives the
source of every release: when a release is published, the source of the
released commit is exported and committed to the public `main` as one commit.

## What a sync does

`scripts/open-source/sync.sh --ref COMMIT [--push]`:

1. Exports the commit with `export.sh`: the same paths left out
   (`exclude.txt`), the same rewrites (`scrub.tsv`), the same public files
   (`overlay/`), and the same scan (gitleaks over files and history, personal
   data, forbidden files, the word list with its allowlist, the license gate).
   A scan that is not clean stops the sync before anything is pushed.
2. Clones the public `main` into a new folder.
3. Checks every commit on the public `main` since the last sync. Each must
   be carried by the released commit: some commit in its private history
   names it with a `Public-Commit: <public sha>` trailer (see "Pull requests
   merged on the public side" below). If one is not, the sync refuses
   (exit 4) and lists it, because replacing the tree would erase that change.
4. Replaces the clone's tree with the export's and commits it with a
   `Private-Commit: <sha>` trailer, so each public commit names the release
   commit it came from. With `--push` it pushes; without, it stops there (a
   dry run) and prints where the commit waits.

It never rewrites history and never force-pushes. Each run writes a new
`~/yab-sync-<stamp>` folder; after a push it keeps the newest three.

## When it runs

`release.sh` starts it in the background right after a release is published
and the register is updated, with `--ref` set to the released commit and
`--push`. It runs once per release (for a release split into halves, after the
arm64 half). It never fails or holds a release: its output goes to
`~/Library/Logs/yab-open-source-sync-<version>.log`, and a refused scan or
push only shows there. `YAB_OPEN_SOURCE_SYNC=0 ./release.sh` skips it.

When a sync was refused, read the log, fix the cause on the release line
(a new name for the word list's allowlist, a path for `exclude.txt`, a
rewrite for `scrub.tsv`, or the source itself), and run it again by hand:

    scripts/open-source/sync.sh --ref v<version>            # dry run
    scripts/open-source/sync.sh --ref v<version> --push

A later release's sync carries everything before it, so a skipped one is
caught up by the next.

The push runs CI on the public `main` like any push. Its parse and design
checks compare with the commit before the push; when that commit isn't in
the clone, they compare with `HEAD~1` instead, so a sync never turns `main`
red over a missing base.

## Pull requests merged on the public side

The public repository takes pull requests. They are squash-merged on GitHub
(the repository allows only squash merges), so each one is a single commit on
the public `main` titled `<title> (#N)`. Before the next release, a
maintainer ports it into the private repository:

    scripts/open-source/port-pr.sh N [--branch BRANCH]

on a clean checkout of the branch the next release is cut from. It fetches
the public `main`, finds the commit whose subject ends in `(#N)` (or takes
`--commit SHA`), and applies it as one commit authored by the contributor,
with two trailers:

    Public-Commit: <public sha>
    Public-PR: #N

Paths are mapped back: a file the export takes from `overlay/` (the public
`AGENTS.md`, `CLAUDE.md`) is patched in `scripts/open-source/overlay/`. A
file that `exclude.txt` leaves out is patched where it is, with a warning,
since the export won't publish it. If the pull request touches a line that
`scrub.tsv` rewrote on export, `git am` stops on a conflict; the script
prints the commands to finish (`git am --continue`, then amend in the
trailers). Running it again for a ported pull request says so and does
nothing. It never pushes.

Once the port is in the commit a release is cut from, that release's sync
lists it as `ported:` and replaces the tree as usual. The contributor's change
stays, because it is now part of the private source.

## Rehearsal

`--public PATH` points the sync at a local clone or bare copy of the public
repository instead of GitHub, which is how a change to the export is tried
without pushing anywhere.
