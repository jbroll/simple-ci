#!/usr/bin/env bash
# ci-run.sh — execute a single CI job; spawned by ci-server.tcl
# Usage: ci-run.sh <JOB-ID>
#
# Runs as the server's user and keeps the lock, status and log. Everything that
# executes repo code or touches the job's files goes through as_job.
set -euo pipefail

ID="${1:?ci-run: job ID required}"

# shellcheck source=/dev/null
[ -f "${HOME}/.config/simple-ci/env.sh" ] && . "${HOME}/.config/simple-ci/env.sh"

# Physical path: the job user may not be able to follow a symlink to the scripts.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=ci-as-job.sh
. "$SCRIPT_DIR/ci-as-job.sh"

CI_LOGS="${CI_LOGS:-$HOME/ci-logs}"
CI_WORKSPACE="${CI_WORKSPACE:-$HOME/ci-workspace}"
CI_WORKTREES="${CI_WORKTREES:-/data/john/ci-worktrees}"
CI_TMPROOT="${CI_TMPROOT:-/data/ci/tmp}"
CI_SECRETS_DIR="${CI_SECRETS_DIR:-$HOME/job-secrets}"

STATUSFILE="$CI_LOGS/$ID.status"
LOGFILE="$CI_LOGS/$ID.log"
LOCKFILE="$CI_LOGS/$ID.lock"

log() { printf '[%s] ci-run %s: %s\n' "$(date +%Y-%m-%dT%H:%M:%S)" "$ID" "$*" >&2; }
field() { jq -r --arg k "$1" '.[$k] // empty' "$STATUSFILE"; }

REPO=$(field repo)
COMMIT=$(field commit)
SCRIPT=$(field script)
SUBDIR=$(field subdir)
TAG=$(field tag)
SELECTOR=$(field selector)   # optional test selector from REPO/SUBDIR/SCRIPT:SELECTOR
PREBUILT=$(field worktree)   # non-empty for rsync path; worktree already created

# Job context, exported so job scripts (ci/*) can self-identify — used e.g. by
# org-hooks flake-gate/build-e2e-map to derive ~/ci-flake/<repo>-*.json paths.
export CI_REPO="$REPO"
export CI_COMMIT="$COMMIT"
export CI_JOB_ID="$ID"
# Optional test selector — a job script may run just the matching test(s).
export CI_SELECTOR="$SELECTOR"

log "$REPO @ ${COMMIT:0:8} — ci/$SCRIPT${SUBDIR:+ (in $SUBDIR)}${SELECTOR:+ :$SELECTOR}${TAG:+ #$TAG}${PREBUILT:+ [prebuilt]}"

# The job dir is the worktree's private parent (see ci-rsync.sh).
JOBDIR="$CI_WORKTREES/$REPO-$ID"
WORKTREE="${PREBUILT:-$JOBDIR/$REPO}"
EXIT_CODE=0
JOBTMP="$CI_TMPROOT/$ID"

# Kill the job's ENTIRE descendant process tree on exit/kill — by tree AND by
# session. ci-run.sh runs under setsid ($$ == SID). Two escape hatches must both
# be closed:
#   * setpgid: `npm run` spawns the script in a new process GROUP (escapes a
#     plain `kill -- -$$`) — but it stays in session $$, so `pkill -s $$` gets it.
#   * setsid:  Playwright spawns its webServers DETACHED — a brand-new SESSION —
#     so `pkill -s $$` does NOT reach them. They orphan, keep listening on the
#     slot's ports (backend 3010+slot, vite 5440/5500+slot), and the next job
#     scheduled on that slot dies with "port already in use".
# Walking the PPID tree catches the detached sessions too. Snapshot the tree
# FIRST (before signalling): killing the parents reparents the detached children
# to init and breaks the PPID links, so a kill-then-rescan would miss them.
_descendants() {
    local p
    for p in $(pgrep -P "$1" 2>/dev/null); do
        _descendants "$p"
        printf '%s ' "$p"
    done
}
# A user can only signal its own processes, and the job's belong to the job user.
signal_all() {   # SIGNAL PID...
    local sig=$1; shift
    [[ $# -gt 0 ]] || return 0
    kill "-$sig" "$@" 2>/dev/null || true
    [[ -z "${CI_JOB_USER:-}" ]] || as_job kill "-$sig" "$@" 2>/dev/null || true
}
_cleanup_done=0
do-cleanup() {
    [[ $_cleanup_done -eq 1 ]] && return
    _cleanup_done=1
    trap '' TERM
    local -a tree
    # shellcheck disable=SC2207  # intentional: split the PID list into an array
    tree=( $(_descendants $$) )
    # Graceful first — the whole descendant tree (detached sessions) plus the
    # session group (setpgid groups) — then force-kill any survivors.
    signal_all TERM "${tree[@]}"
    pkill -s $$ -TERM 2>/dev/null || true
    [[ -z "${CI_JOB_USER:-}" ]] || as_job pkill -s $$ -TERM 2>/dev/null || true
    sleep 1
    # shellcheck disable=SC2046  # intentional: split the PID list
    signal_all KILL "${tree[@]}" $(pgrep -s $$ 2>/dev/null | grep -vx "$$")
}

# SIGTERM trap: fired when the kill endpoint signals this process. The job
# runs in the background under `wait`, so the trap runs at once.
on-term() {
    do-cleanup
    { echo ""; echo "=== killed | $(date -u +%Y-%m-%dT%H:%M:%S) ==="; } >> "$LOGFILE" 2>/dev/null || true
    # A prebuilt worktree from before the nested layout has $CI_WORKTREES as
    # its parent, so remove the parent only when it is this job's own dir.
    if [[ "$(dirname "$WORKTREE")" == "$JOBDIR" ]]; then as_job rm -rf "$JOBDIR" || true
    else as_job rm -rf "$WORKTREE" || true; fi
    as_job rm -rf "$JOBTMP/secrets" || true
    echo "kept temp files: $JOBTMP" >> "$LOGFILE" 2>/dev/null || true
    exec 9>&- 2>/dev/null || true
    rm -f "${LOCKFILE:-}"
    exit 143
}
trap on-term TERM

# Acquire lock; write PID so server can kill the process group
exec 9>"$LOCKFILE"
flock 9
printf '%s' "$$" >&9

# Job temp files live here, not in the shared /tmp; the server sweeps what a
# failed or killed job leaves behind.
as_job mkdir -p "$CI_TMPROOT"
as_job mkdir -p -m 700 "$JOBTMP"

: > "$LOGFILE"
# A script that writes to /dev/stdout or /dev/stderr reopens this file as the job
# user. The mode of $CI_LOGS is what keeps other users out.
[[ -z "${CI_JOB_USER:-}" ]] || chmod 666 "$LOGFILE"

# fd 9 stays with this shell: a process the job leaves behind must not hold the lock.
(
    exec 9>&-
    export TMPDIR="$JOBTMP" TMP="$JOBTMP" TEMP="$JOBTMP"
    echo "=== simple-ci job $ID ==="
    echo "repo:    $REPO"
    if [ -n "$PREBUILT" ]; then
        echo "base:    $COMMIT  (origin/HEAD, replaced by the files that were pushed)"
    else
        echo "commit:  $COMMIT"
    fi
    echo "script:  ci/$SCRIPT"
    [ -n "$TAG"      ] && echo "tag:     $TAG"
    [ -n "$SUBDIR"   ] && echo "subdir:  $SUBDIR"
    [ -n "$PREBUILT" ] && echo "source:  rsync (prebuilt worktree)"
    echo "started: $(jq -r '.started // ""' "$STATUSFILE")"
    echo ""

    if [[ -z "$PREBUILT" ]]; then
        git -C "$CI_WORKSPACE/$REPO" fetch --quiet origin ||
            echo "ci-run: fetch failed; using the commits the clone already has"
        # Record worktree path so DELETE /job/:id can clean it up via sci clean
        jq -c --arg w "$WORKTREE" '. + {"worktree":$w}' \
            "$STATUSFILE" > "$STATUSFILE.tmp.$$" && mv "$STATUSFILE.tmp.$$" "$STATUSFILE"
        as_job mkdir -p "$JOBDIR"
        as_job "$SCRIPT_DIR/ci-checkout.sh" "$CI_WORKSPACE/$REPO" "$COMMIT" "$WORKTREE"
    fi

    if [[ -d "$CI_SECRETS_DIR/$REPO.$SCRIPT" ]]; then
        as_job mkdir -p -m 700 "$JOBTMP/secrets"
        tar -C "$CI_SECRETS_DIR/$REPO.$SCRIPT" -cf - . |
            as_job tar -C "$JOBTMP/secrets" --no-same-owner -xf -
        export CI_JOB_SECRETS="$JOBTMP/secrets"
    fi

    "$SCRIPT_DIR/ci-deps.sh" fetch "$WORKTREE"
    as_job "$SCRIPT_DIR/ci-job.sh" "$WORKTREE" "$SCRIPT" "$SUBDIR"
) >> "$LOGFILE" 2>&1 &
wait $! || EXIT_CODE=$?

# Kill any orphaned descendants in our session that the run script
# may have spawned in a new process group via setpgid.
do-cleanup

if [[ $EXIT_CODE -eq 0 ]]; then
    as_job rm -rf -- "$JOBTMP"
else
    as_job rm -rf -- "$JOBTMP/secrets"
    echo "kept temp files: $JOBTMP" >> "$LOGFILE"
fi

FINISHED="$(date -u +%Y-%m-%dT%H:%M:%S)"
{ echo ""; echo "=== exit $EXIT_CODE | $FINISHED ==="; } >> "$LOGFILE"

STATUS=$([ "$EXIT_CODE" -eq 0 ] && echo "pass" || echo "fail")
jq -c --arg s "$STATUS" --argjson e "$EXIT_CODE" --arg f "$FINISHED" \
    '. + {"status":$s,"exit":$e,"finished":$f}' \
    "$STATUSFILE" > "$STATUSFILE.tmp.$$"
mv "$STATUSFILE.tmp.$$" "$STATUSFILE"

exec 9>&-
rm -f "$LOCKFILE"

log "$STATUS (exit $EXIT_CODE)"
