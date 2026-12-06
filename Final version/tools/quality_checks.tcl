# Report parser intentionally fails closed if the Vivado timing table is unavailable.
proc ec551::timing_metrics {report} {
    set in_summary 0
    foreach line [split $report "\n"] {
        if {[string first "WNS(ns)" $line] >= 0 && [string first "TNS(ns)" $line] >= 0} {
            set in_summary 1
            continue
        }
        if {!$in_summary || ![regexp {^\s*[-+]?[0-9]} $line]} { continue }
        set fields [regexp -all -inline {\S+} $line]
        if {[llength $fields] < 12} { error "Unrecognized timing summary row: $line" }
        foreach field [lrange $fields 0 11] {
            if {![string is double -strict $field]} { error "Non-numeric timing summary: $line" }
        }
        return [dict create WNS [lindex $fields 0] TNS [lindex $fields 1] setup_failing [lindex $fields 2] setup_total [lindex $fields 3] WHS [lindex $fields 4] THS [lindex $fields 5] hold_failing [lindex $fields 6] WPWS [lindex $fields 8] TPWS [lindex $fields 9] pulse_failing [lindex $fields 10]]
    }
    error "No complete Design Timing Summary found; bitstream generation stopped."
}
proc ec551::check_timing_metrics {metrics} {
    if {[dict get $metrics setup_total] <= 0} { error "No setup endpoints were timed." }
    foreach name {WNS TNS WHS THS WPWS TPWS} {
        if {[dict get $metrics $name] < 0.0} { error "Timing failed: $name = [dict get $metrics $name] ns. See timing_summary.rpt." }
    }
    foreach name {setup_failing hold_failing pulse_failing} {
        if {[dict get $metrics $name] != 0} { error "Timing failed: $name = [dict get $metrics $name]. See timing_summary.rpt." }
    }
}
proc ec551::write_text {path contents} {
    set fd [open $path w]
    puts $fd $contents
    close $fd
}
