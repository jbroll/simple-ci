# worktree-cap.tcl — bound worktree disk usage per repo.
#
# Age-based expiry (expire-old-jobs) bounds a worktree's lifetime, not how many
# accumulate: a dispatch burst can pile up N x <worktree size> before any TTL
# fires. This enforces CI_MAX_WORKTREES_PER_REPO as a backstop: per repo, only
# the newest terminal-state jobs keep their worktrees; older ones are reaped
# immediately, oldest first. Status/log records are untouched (they live out
# their CI_JOB_TTL) — only the heavy worktree dirs go.
#
# Safety rules (shared with expire-old-jobs):
# - live jobs (running/rsyncing/queued) are never touched;
# - jobs with no worktree field are skipped;
# - a cap <= 0 disables enforcement.
#
# Requires from the caller: read-file, job-timestamp, parse-iso-time,
# remove-job-worktree; globals CI_LOGS, CI_MAX_WORKTREES_PER_REPO.

proc enforce-worktree-cap {} {
    global CI_LOGS CI_MAX_WORKTREES_PER_REPO
    if {![info exists CI_MAX_WORKTREES_PER_REPO] || $CI_MAX_WORKTREES_PER_REPO <= 0} return
    set byrepo {}
    foreach f [glob -nocomplain -directory $CI_LOGS *.status] {
        if {[catch {
            set data [read-file $f]
            if {[regexp {"status":"(?:running|rsyncing|queued)"} $data]} continue
            if {![regexp {"worktree":"([^"]+)"} $data -> worktree]} continue
            if {![regexp {"repo":"([^"]+)"} $data -> repo]} continue
            set ts [job-timestamp $data]
            if {$ts eq ""} {
                set epoch [file mtime $f]
            } else {
                set epoch [parse-iso-time $ts]
            }
            dict lappend byrepo $repo [list $epoch [file rootname [file tail $f]] $data]
        } err] == 1} {
            puts stderr "enforce-worktree-cap: [file tail $f]: $err"
        }
    }
    dict for {repo jobs} $byrepo {
        set ordered [lsort -integer -decreasing -index 0 $jobs]
        foreach job [lrange $ordered $CI_MAX_WORKTREES_PER_REPO end] {
            lassign $job epoch id data
            if {[catch {remove-job-worktree $data} err]} {
                puts stderr "enforce-worktree-cap: $repo/$id: $err"
            }
        }
    }
}
