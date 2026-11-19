#!/usr/bin/env bash
# test-tmpdir.sh — ci-run.sh gives each job a private TMPDIR, removes it when the
# job passes, keeps it and logs its path when the job fails.
# Usage: ./test-tmpdir.sh   (CI_RUN_SH overrides the runner under test)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CI_RUN_SH="${CI_RUN_SH:-$HERE/ci-run.sh}"

ROOT=$(mktemp -d)
trap 'rm -rf "$ROOT"' EXIT

export HOME="$ROOT/home"
export CI_LOGS="$ROOT/logs" CI_WORKSPACE="$ROOT/ws" CI_WORKTREES="$ROOT/wt" CI_TMPROOT="$ROOT/tmp"
mkdir -p "$HOME" "$CI_LOGS" "$CI_WORKSPACE" "$CI_WORKTREES"

git init -q "$CI_WORKSPACE/demo"
(
    cd "$CI_WORKSPACE/demo"
    mkdir ci
    cat > ci/pass <<'SH'
#!/bin/sh
touch "$TMPDIR/scratch"; echo "tmp=$TMPDIR TMP=$TMP TEMP=$TEMP"
SH
    cat > ci/fail <<'SH'
#!/bin/sh
touch "$TMPDIR/scratch"; exit 3
SH
    chmod +x ci/pass ci/fail
    git add ci
    git -c user.name=t -c user.email=t@t commit -q -m init
)
COMMIT=$(git -C "$CI_WORKSPACE/demo" rev-parse HEAD)

PASS=0 FAIL=0
check() {
    local desc="$1"; shift
    if "$@"; then
        printf '  ok  %s\n' "$desc"; PASS=$((PASS+1))
    else
        printf '  FAIL %s\n' "$desc"; FAIL=$((FAIL+1))
    fi
}

run_job() {
    local id="$1" script="$2"
    printf '{"repo":"demo","commit":"%s","script":"%s","status":"running"}\n' \
        "$COMMIT" "$script" > "$CI_LOGS/$id.status"
    setsid -w "$CI_RUN_SH" "$id" > /dev/null 2>&1 || true
}

P=aaaaaaaaaaaaaaaa
F=bbbbbbbbbbbbbbbb

run_job $P pass
check "pass: job saw TMPDIR, TMP and TEMP set to its folder" \
    grep -q "tmp=$CI_TMPROOT/$P TMP=$CI_TMPROOT/$P TEMP=$CI_TMPROOT/$P" "$CI_LOGS/$P.log"
check "pass: folder removed" test ! -e "$CI_TMPROOT/$P"
check "pass: log has no kept-temp line" test "$(grep -c 'kept temp files' "$CI_LOGS/$P.log")" = 0

run_job $F fail
check "fail: folder kept" test -e "$CI_TMPROOT/$F/scratch"
check "fail: folder mode is 700" test "$(stat -c %a "$CI_TMPROOT/$F")" = 700
check "fail: log names the kept folder" grep -qx "kept temp files: $CI_TMPROOT/$F" "$CI_LOGS/$F.log"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
