# shellcheck shell=bash
# Sourced after env.sh by the scripts that run as the server's user.

# Only these cross to the job user. Anything else a job needs comes from the
# job user's own ~/.config/simple-ci/env.sh.
JOB_ENV=(PATH TMPDIR TMP TEMP
    CI_WORKSPACE CI_WORKTREES CI_DEPS_DIR CI_TMPROOT CI_JOB_WORKSPACE CI_JOB_TIMEOUT
    CI_REPO CI_COMMIT CI_JOB_ID CI_SELECTOR CI_SLOT_INDEX CI_JOB_SECRETS)

# as_job CMD... — run CMD as $CI_JOB_USER, or as the current user when it is unset.
as_job() {
    if [[ -z "${CI_JOB_USER:-}" ]]; then "$@"; return; fi
    local v
    local -a vars=()
    for v in "${JOB_ENV[@]}"; do
        [[ -n "${!v+x}" ]] && vars+=("$v=${!v}")
    done
    # The caller's directory may be one the job user cannot enter.
    (cd / && exec sudo -n -H -u "$CI_JOB_USER" -- \
        env -u SUDO_COMMAND -u SUDO_USER -u SUDO_UID -u SUDO_GID -u SUDO_HOME "${vars[@]}" "$@")
}
