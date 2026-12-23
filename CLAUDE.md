# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

See `README.md` for architecture, configuration reference, HTTP API, and setup instructions.

## Client CLI

All client commands are in `sci` (single script, symlinked to `~/bin/sci`):

```
sci stat [-w [INTERVAL]] [-n COUNT] [-s STATUS]
sci push REPO[/SUBDIR]/SCRIPT
sci wait JOB-ID
sci kill JOB-ID
sci clean [-s STATUS] [-a] [-n] [-k COUNT]
```

`SCRIPT` is the name of an executable in the repo's `ci/` directory (e.g. `test`, `smoke`). Script names must match `^[a-zA-Z0-9_-]+$` — no colons or slashes. Job IDs accept a unique prefix of 4+ hex chars.

The old individual scripts (`ci-push.sh`, `ci-wait.sh`, `ci-stat.sh`, `ci-kill.sh`, `ci-clean.sh`) have been removed.

## How jobs run

`ci-run.sh` executes `$WORKTREE/ci/$SCRIPT` directly — there is no implicit `npm install` or any other setup step. Each repo owns its full build and test invocation inside its `ci/` script. The runner:

1. Checks the commit out at `$CI_WORKTREES/<repo>-<id>/<repo>` (or uses the prebuilt rsync tree), and fetches the clones of its `CI_DEPS`
2. Starts `ci-job.sh` as `$CI_JOB_USER`, which checks that `ci/$SCRIPT` exists and is executable
3. Runs `ci-deps.sh sync`: for each repo in the worktree's `CI_DEPS` (from `ci/simple-ci.conf`), builds its `origin/HEAD` once into read-only `$CI_DEPS_DIR/<dep>-<sha>` with the dependency's own `ci/build`, symlinks it at `<jobdir>/<dep>`, and logs `dep: <dep> <sha>`. Any failure fails the job; there is no fallback to an older SHA
4. `cd`s to the worktree root ( or `$WORKTREE/$SUBDIR` if subdir is set)
5. Executes `ci/$SCRIPT` with a `CI_JOB_TIMEOUT` (default 3600s) deadline, with `--kill-after=10` for a hard SIGKILL after the grace period

## Gotchas

- **`sci push` tests your local working tree, NOT the pushed commit.** `ci-rsync.sh` checks out `origin/HEAD` (the base) and then rsyncs your **entire local working tree** onto it with `--delete` (`rsync -a --checksum --delete $CI_RSYNC_ARGS --filter=':- .gitignore' --exclude=.git .`), so the worktree's tracked files **mirror yours exactly**. **Local uncommitted/unpushed changes — adds, edits, AND deletes — are all tested**; you do NOT need to push to GitHub for a local fix to be picked up. (`--delete` skips excluded paths, so `.git` and gitignored artifacts like `node_modules`/`dist` are left intact.) The `checked out <sha>` line is just the base. `CI_RSYNC_ARGS --include` rules only force gitignored corpora into the overlay; they don't restrict it. To test exactly a committed commit with no overlay, use the HTTP path (`POST /job` with repo+commit+script). See the `ci-rsync.sh` header comment for the full explanation.
- **Nested worktree layout**: the job dir `$CI_WORKTREES/<repo>-<id>/` is the worktree's parent so `file:../dep` resolves per job. The status `worktree` field is the inner `<repo>` path; cleanup removes the job dir too and still handles old flat-layout worktrees.
- **Two users**: with `CI_JOB_USER` set, anything that runs repo code or reads, writes or deletes in a job's tree must go through `as_job` (bash) or `as-job` (Tcl). That includes sourcing a repo's `ci/simple-ci.conf` and following a path inside a worktree. The server's user must never run git in a job's tree. See README "Job user".
- **Kill signals only `ci-run.sh`**: signalling its group first would orphan detached children before `do-cleanup` has walked the tree.
- **Dependency SHA dirs are read-only and share hardlinked `node_modules` files**: never `chmod -R u+w` one (that unlocks every SHA sharing the inodes); make only directories writable before removal. A consumer's `npm install` that writes into a `file:` dependency fails the job.
- **`-server` not `-local`**: Wapp's `-local` tries to open a browser. Always use `-server <addr>:<port>`.
- **`set -e` + exit codes**: `cmd || VAR=$?` to capture exit code under `set -e`; a bare command followed by `$?` on the next line will never see a non-zero value.
- **`IFS` and empty fields**: `IFS=$'\t'` collapses consecutive tabs (tab is IFS whitespace). Use a non-whitespace delimiter (e.g. `|`) with `join("|")` in jq when fields may be empty.
- **setsid + session-wide kill**: `ci-run.sh` is spawned with `setsid` so PID == PGID == SID. `do-cleanup` uses `pkill -s $$` to kill every process in the session, catching children that called `setpgid` to escape a plain process-group kill.
- **Zombie detection timing**: The `maintenance` proc runs every 10s independently of dispatch. This gives `ci-run.sh` enough time to acquire its flock before the stale-job check runs.
- **Worktree count cap**: `enforce-worktree-cap` (`worktree-cap.tcl`, covered in `ci/unit`) keeps at most `CI_MAX_WORKTREES_PER_REPO` (default 5) terminal-state worktrees per repo, oldest first. Live (running/rsyncing/queued) jobs are never touched, and status/log records keep their full `CI_JOB_TTL`.
- **Status files go away**: `ci-rsync.sh` removes the status file of a push that failed. List them with `status-files` (`status-files.tcl`, covered in `ci/unit`), and re-arm a timer loop before its work, so that an error costs one pass and not the loop.
- **Atomic status writes**: Always use `atomic-write` (tmp + mv) in Tcl and the `jq > tmp && mv` pattern in bash to avoid partial reads.
- **wapp-route page-name collision**: `wapp-route METHOD /a/b/c` and `wapp-route METHOD /a/x` both generate `wapp-page-a-METHOD`, so the last definition silently wins. The `POST /job` (create) and `POST /job/:id/kill` handlers are merged into one proc that dispatches on `PATH_TAIL` to avoid this.
- **`resolve-job-id` must verify existence**: For full 16-char IDs, the fast path must still check that the `.status` file exists, otherwise `read-file` throws an uncaught error.

## Deployment on the CI host

Only `ci-server` is runit-supervised. After pushing changes:

```bash
ssh "$CI_HOST" 'git -C ~/src/simple-ci pull --recurse-submodules && sudo sv restart ci-server'
```

The `wapp/` Tcl framework is a git submodule. First deploy after this change
needs `git -C ~/src/simple-ci submodule update --init`.

Logs via svlogd: `/var/log/ci-server/`.

## Smoke Testing simple-ci

`ci/` contains scripts pushable via `sci push simple-ci/SCRIPT`:

- `ci/smoke` — HTTP API smoke tests (health, jobs, error validation)
- `ci/lint`  — shellcheck on the shell scripts (ci-run, ci-rsync, ci-deps, sci, ci-setup, ci/smoke, ci/e2e)
- `ci/e2e`   — boots an ephemeral ci-server from the worktree and runs real pass+fail jobs through the full lifecycle (dispatch → ci-run → worktree → status), plus the dispatch hooks and dependency sync/prune. Run locally as `./ci/e2e` before deploying

Requires `simple-ci` in the CI host's ci-workspace:
```bash
ssh "$CI_HOST" 'git clone ~/src/simple-ci ~/ci-workspace/simple-ci'
```

Run after any deployment:
```bash
sci push simple-ci/smoke && sci wait <job-id>
sci push simple-ci/lint  && sci wait <job-id>
```

Or run locally: `CI_SERVER_URL=http://buildhost:8080 ./ci/smoke`

## Target Repos on the CI host

| Repo | Remote | Script | Notes |
|---|---|---|---|
| `simple-ci` | github:jbroll/simple-ci | `smoke`, `lint`, `e2e` | CI self-tests |
| `wicketmap` | github:jbroll/wicketmap | `test` | `ci/test` sources `ci/setup.sh` (secrets, .env.local) then runs `npm install && npm run test:run`; `CI_DEPS="jbr-jazz nmea-widgets jazz-mock"` |
| `jscadui` | github:jbroll/jscadui | `test` | `ci/test` runs `npm install` at repo root then `npm install && npm run test:local` in `packages/openscad` |
| `jbr-jazz` | github:jbroll/jbr-jazz | dependency | built by sci from its `ci/build` |
| `nmea-widgets` | github:jbroll/nmea-widgets | dependency | same |
| `jazz-mock` | github:jbroll/jazz-mock | dependency | same |
