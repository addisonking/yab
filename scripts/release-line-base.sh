#!/bin/bash
# SessionStart hook: a new agent worktree starts from the release line.
#
# Releases are cut from origin/main. This checkout's local main fell behind it
# (on 2026-11-15 origin/main had 1923 commits local main lacked), so a session
# worktree made from local main wrote fixes against code that no longer
# ships, and they would not port (the favicon fix for row 3104, written
# against a 12-day-old Icons.swift). A fresh worktree is moved onto
# origin/main before any work starts.
#
# Acts only on a worktree under .claude/worktrees whose branch has no commits
# of its own past local main and whose tree is clean, so nothing is ever lost.
# Anything else is left alone. Never fails the session.
set -u
top="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
case "$top" in */.claude/worktrees/*) ;; *) exit 0 ;; esac
cd "$top" || exit 0
branch="$(git symbolic-ref -q --short HEAD)" || exit 0
case "$branch" in main|release/*) exit 0 ;; esac
[ -z "$(git status --porcelain 2>/dev/null)" ] || exit 0
git rev-parse -q --verify refs/heads/main >/dev/null || exit 0
# Own commits past local main: already working, leave it.
[ "$(git rev-list --count main..HEAD 2>/dev/null)" = 0 ] || exit 0
git fetch -q origin main 2>/dev/null || exit 0
target="$(git rev-parse -q --verify origin/main)" || exit 0
[ "$(git rev-parse HEAD)" = "$target" ] && exit 0
if git checkout -q -B "$branch" "$target" 2>/dev/null; then
  echo "release-line-base: this worktree now starts from origin/main ($(git rev-parse --short "$target")), the line releases are cut from. Local main is behind it for product code: don't base fixes on local main, and check a fix's ancestry against origin/main."
fi
exit 0
