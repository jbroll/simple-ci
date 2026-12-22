# Age-based removal of leftover temp files. Sourced by ci-server.tcl and ci/unit.
# Requires from the caller: job-remove, which deletes a path as the job user.

# Entries under the per-job tmp root older than $max_age seconds: kept folders
# of failed jobs, and what a killed runner left behind.
proc sweep-job-tmp {root max_age} {
    if {![file isdirectory $root]} return
    set now [clock seconds]
    foreach p [glob -nocomplain -directory $root *] {
        if {$now - [file mtime $p] < $max_age} continue
        remove-tmp-entry $p
    }
}

# Top-level entries of the shared temp dir owned by $owner and untouched for
# $max_age seconds: the backstop for tools that ignore TMPDIR. The skip list is
# live state of other tools (rootless podman, Playwright, tsx sockets).
proc sweep-host-tmp {dir max_age owner} {
    set now [clock seconds]
    foreach p [glob -nocomplain -directory $dir *] {
        set name [file tail $p]
        if {[string match storage-run-* $name] || [string match playwright* $name]
            || [string match tsx-* $name]} continue
        if {[catch {file lstat $p st}]} continue
        if {$now - $st(mtime) < $max_age} continue
        if {[catch {file attributes $p -owner} o] || $o ne $owner} continue
        remove-tmp-entry $p
    }
}

proc remove-tmp-entry {p} {
    if {[catch {job-remove $p} err]} {
        puts stderr "sweep-tmp: $p: $err"
    }
}
