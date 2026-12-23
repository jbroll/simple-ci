# The status files of a directory, oldest first. ci-rsync.sh removes the file of a
# push that failed, so one can go away between the listing and the look at its age.
proc status-files {dir} {
    set aged {}
    foreach f [glob -nocomplain -directory $dir *.status] {
        if {![catch {file mtime $f} mtime]} { lappend aged [list $mtime $f] }
    }
    return [lmap item [lsort -integer -index 0 $aged] {lindex $item 1}]
}
