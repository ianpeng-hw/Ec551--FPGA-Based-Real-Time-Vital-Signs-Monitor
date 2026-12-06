# Batch entry point used by build_bitstream.bat. Never programs a device.
source [file join [file dirname [info script]] create_project.tcl]
source [file join $ec551::tools_dir quality_checks.tcl]
file mkdir $ec551::reports

proc ec551::require_completed {name} {
    set run [get_runs $name]
    set status [get_property STATUS $run]
    if {[get_property PROGRESS $run] ne "100%" || ![string match "*Complete*" $status]} {
        error "$name did not finish successfully: $status. Inspect its runme.log."
    }
}

proc ec551::run_failed {status} {
    # Only terminal failures are eligible. Successful or active runs are never
    # reset merely because a rebuild was requested.
    return [expr {![regexp -nocase {complete|running|queued|waiting|launching} $status]
                  && [regexp -nocase {\m(ERROR|FAILED)\M} $status]}]
}

proc ec551::archive_failed_run {name status} {
    variable project_dir
    variable reports
    set run [get_runs $name]
    set expected_dir [file normalize [file join $project_dir ppg_integrated.runs $name]]
    set run_dir [file normalize [get_property DIRECTORY $run]]
    if {$run_dir ne $expected_dir || ![file isdirectory $run_dir]} {
        error "Cannot safely archive failed $name: expected $expected_dir, got $run_dir. No run was reset."
    }
    set stamp [clock format [clock seconds] -format {%Y%m%d_%H%M%S}]
    set archive [file join $reports failed_runs ${name}_${stamp}_[clock clicks]]
    file mkdir $archive
    # Copy before reset_runs, which removes generated run output. Any copy or
    # status-write error stops the build with the original run still intact.
    # Windows glob patterns can overlap for dotfiles; copy each source once.
    set diagnostic_files [lsort -unique [glob -nocomplain -types f -directory $run_dir *.log *.jou *.str *.rst .*.rst]]
    foreach path $diagnostic_files {
        file copy $path [file join $archive [file tail $path]]
    }
    ec551::write_text [file join $archive status.txt] [join [list \
        "Run: $name" "Status: $status" \
        "Progress: [get_property PROGRESS $run]" \
        "Needs refresh: [get_property NEEDS_REFRESH $run]" \
        "Run directory: $run_dir"] "\n"]
    return $archive
}

# A previous hook/compile failure needs a reset before launch_runs can retry.
# Check the child first: resetting synthesis can also reset its implementation.
set synth_status [get_property STATUS [get_runs synth_1]]
set impl_status [get_property STATUS [get_runs impl_1]]
if {[ec551::run_failed $synth_status]
        && ![ec551::run_failed $impl_status]
        && ![string equal -nocase [string trim $impl_status] "Not started"]} {
    error "synth_1 failed, but impl_1 is '$impl_status'. Reset the affected runs manually; no completed or active implementation was reset."
}
set failed_runs {}
foreach name {synth_1 impl_1} {
    set status [get_property STATUS [get_runs $name]]
    if {[ec551::run_failed $status]} {
        set archive [ec551::archive_failed_run $name $status]
        puts "Preserved failed $name diagnostics: $archive"
        lappend failed_runs $name
    }
}
foreach name $failed_runs {
    # Resetting synth_1 may already have reset the failed dependent impl_1.
    if {[ec551::run_failed [get_property STATUS [get_runs $name]]]} {
        reset_runs $name
        puts "Reset failed $name for retry."
    }
}

foreach name {synth_1 impl_1} {
    if {[get_property NEEDS_REFRESH [get_runs $name]]} {
        error "$name is out of date. In Vivado Design Runs, reset the affected run, then run this build again. Existing run results were preserved."
    }
}
if {![string match "*Complete*" [get_property STATUS [get_runs synth_1]]]} {
    launch_runs synth_1 -jobs 4
    wait_on_run synth_1
}
ec551::require_completed synth_1
set impl_status [get_property STATUS [get_runs impl_1]]
if {![string match "route_design Complete*" $impl_status] && ![string match "write_bitstream Complete*" $impl_status]} {
    launch_runs impl_1 -to_step route_design -jobs 4
    wait_on_run impl_1
}
ec551::require_completed impl_1
open_run impl_1

# The input XDC must contain the intended 100 MHz internal clock.
set clk [get_clocks -quiet sys_clk]
if {[llength $clk] != 1 || abs([get_property PERIOD $clk] - 10.0) > 0.001} {
    error "Expected exactly one sys_clk with a 10.000 ns period."
}
set timing_report [report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose -max_paths 10 -return_string]
ec551::write_text [file join $ec551::reports timing_summary.rpt] $timing_report
set metrics [ec551::timing_metrics $timing_report]
ec551::write_text [file join $ec551::reports timing_metrics.txt] $metrics
report_utilization -file [file join $ec551::reports utilization.rpt]
report_route_status -file [file join $ec551::reports route_status.rpt]
report_drc -no_waivers -name ec551_all_drc -file [file join $ec551::reports drc.rpt]
# UG895/UG835: use the factory decks for default design and bitstream checks.
# Other available rules can belong to flows such as platform export.
set scoped_checks {}
foreach deck_name {default bitstream_checks} {
    set deck [get_drc_ruledecks $deck_name]
    if {[llength $deck] != 1} { error "Required DRC rule deck '$deck_name' is unavailable; refusing an unchecked build." }
    set deck_checks [get_drc_checks -of_objects $deck]
    if {![llength $deck_checks]} { error "Required DRC rule deck '$deck_name' has no checks; refusing an unchecked build." }
    set scoped_checks [concat $scoped_checks $deck_checks]
}
set scoped_checks [lsort -unique $scoped_checks]
report_drc -no_waivers -name ec551_bitstream_drc -ruledecks [get_drc_ruledecks bitstream_checks] -file [file join $ec551::reports drc_bitstream.rpt]
puts "Blocking DRC scope: default + bitstream_checks"
# Read severity from rule objects without changing enabled states or severity.
set blocking_checks {}
foreach check $scoped_checks {
    set severity [string toupper [get_property SEVERITY $check]]
    if {$severity eq "ERROR" || $severity eq "CRITICAL WARNING"} { lappend blocking_checks $check }
}
if {![llength $blocking_checks]} { error "No blocking DRC checks were found; refusing an unchecked build." }
report_drc -no_waivers -name ec551_blocking_drc -checks $blocking_checks -file [file join $ec551::reports drc_blocking.rpt]
set violations [get_drc_violations -name ec551_blocking_drc]
if {[llength $violations]} { error "Blocking DRC violations remain: $violations. See drc_blocking.rpt." }
ec551::check_timing_metrics $metrics
puts "Timing passed for constrained paths: $metrics"
puts "Review timing_summary.rpt for unconstrained external I/O; see docs/build_notes.md."
close_design
if {![string match "write_bitstream Complete*" [get_property STATUS [get_runs impl_1]]]} {
    launch_runs impl_1 -to_step write_bitstream -jobs 4
    wait_on_run impl_1
}
ec551::require_completed impl_1
set bitstream [file join [get_property DIRECTORY [get_runs impl_1]] max30102_filtered_top.bit]
ec551::require_file $bitstream
puts "BUILD PASSED: $bitstream"
puts "Timing/DRC reports: $ec551::reports"
puts "No board was programmed. Inspect reports before programming manually."
