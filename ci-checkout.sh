#!/usr/bin/env bash
# ci-checkout.sh — check out one commit of a base clone into a new directory.
# Usage: ci-checkout.sh CLONE COMMIT DIR   (as the job user)
#
# DIR gets its own .git that borrows CLONE's objects, so a job can write to its
# repository while the clone, whose hooks and config the server's git obeys,
# stays read-only to it.
set -euo pipefail

clone=${1:?ci-checkout: CLONE COMMIT DIR} commit=${2:?ci-checkout: COMMIT} dir=${3:?ci-checkout: DIR}

base() { git -c safe.directory='*' -C "$clone" "$@"; }

gitdir=$(base rev-parse --path-format=absolute --git-common-dir)
git -c init.defaultBranch=main init -q "$dir"
echo "$gitdir/objects" > "$dir/.git/objects/info/alternates"
[[ -f "$gitdir/shallow" ]] && cp "$gitdir/shallow" "$dir/.git/shallow"
if url=$(base config --get remote.origin.url); then git -C "$dir" remote add origin "$url"; fi
base for-each-ref --format='create %(refname) %(objectname)' refs/remotes/origin refs/tags |
    git -C "$dir" update-ref --stdin
git -C "$dir" checkout -q --detach "$commit"
echo "checked out $(git -C "$dir" rev-parse HEAD)"
