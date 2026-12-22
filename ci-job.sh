#!/usr/bin/env bash
# ci-job.sh — the part of a job that runs repo code; started by ci-run.sh as the
# job user.
# Usage: ci-job.sh WORKTREE SCRIPT [SUBDIR]
set -euo pipefail

WORKTREE=${1:?ci-job: WORKTREE SCRIPT [SUBDIR]} SCRIPT=${2:?ci-job: SCRIPT} SUBDIR=${3:-}

# shellcheck source=/dev/null
[ -f "${HOME}/.config/simple-ci/env.sh" ] && . "${HOME}/.config/simple-ci/env.sh"
# A job that starts a server of its own must not have that one switch users.
unset CI_JOB_USER

# The host's system npm is older than the repos need, so jobs use npm 12 from the job user's ~/.local.
# The lock keeps concurrent jobs from installing it over each other.
export PATH="$HOME/.local/bin:$PATH"
case "$(npm -v 2>/dev/null)" in
    12.*) ;;
    *) flock "$HOME/.local-npm.lock" npm install -g --prefix "$HOME/.local" npm@12 >&2; hash -r ;;
esac

# Repos share one browser cache, and installing one Playwright version deletes
# the versions it thinks are unused, including those another repo needs.
export PLAYWRIGHT_SKIP_BROWSER_GC=1

RUN_SCRIPT="$WORKTREE/ci/$SCRIPT"
if [[ ! -x "$RUN_SCRIPT" ]]; then
    echo "ci-run: $RUN_SCRIPT not found or not executable" >&2
    exit 1
fi

"$(dirname "${BASH_SOURCE[0]}")/ci-deps.sh" sync "$WORKTREE"

# Repo scripts keep state beside the clones in $CI_WORKSPACE; the job user gets its own copy of that place.
export CI_WORKSPACE="${CI_JOB_WORKSPACE:-${CI_WORKSPACE:-$HOME/ci-workspace}}"

cd "$WORKTREE${SUBDIR:+/$SUBDIR}"
exec timeout --kill-after=10 "${CI_JOB_TIMEOUT:-3600}" "$RUN_SCRIPT"
