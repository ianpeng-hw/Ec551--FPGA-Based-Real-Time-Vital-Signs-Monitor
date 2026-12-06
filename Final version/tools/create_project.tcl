# In Vivado's Tcl Console: source C:/FPGA/EC551_Integrated_Demo/tools/create_project.tcl
# Or use tools/create_project.bat. This script never overwrites an existing project.
source [file join [file dirname [info script]] common.tcl]
ec551::check_paths
ec551::check_version

if {[file exists $ec551::project_file]} {
    ec551::open_existing
    puts "Opened existing bundle project: $ec551::project_file"
    puts "Its existing settings were preserved. If the bundle moved, rename its generated vivado folder and create the project again."
    return
}
if {[current_project -quiet] ne ""} {
    error "Another project is open. Use a fresh Vivado window; your current project was not modified."
}
if {[file exists $ec551::project_dir]} {
    error "The generated project directory already exists without its expected .xpr. Rename that directory before retrying: $ec551::project_dir"
}
foreach name {max30102_filtered_top.v max30102_stream_top.v ppg_butterworth_bp.v ppg_monitor_uart.v npu.v mac.v nexys_a7_base.xdc uart_tx.xdc data/quant_params.vh data/weights.mem data/biases.mem} {
    ec551::require_file [file join $ec551::rtl $name]
}

# Only the extracted bundle is referenced. No source is imported from an old project.
create_project ppg_integrated $ec551::project_dir -part xc7a100tcsg324-1
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]
set_property target_simulator XSim [current_project]
set rtl_sources {}
foreach path [lsort [concat [glob -nocomplain [file join $ec551::rtl *.v]] [glob -nocomplain [file join $ec551::rtl *.sv]]]] {
    if {![string match "tb_*" [file tail $path]]} { lappend rtl_sources $path }
}
add_files -fileset sources_1 $rtl_sources
set headers [glob -nocomplain [file join $ec551::rtl data *.vh]]
add_files -fileset sources_1 $headers
set_property file_type {Verilog Header} [get_files $headers]
# quant_params.vh defines localparams inside npu; it must NOT be a global include.
set_property is_global_include false [get_files $headers]
set_property include_dirs [list $ec551::rtl] [get_filesets sources_1]
set_property top max30102_filtered_top [get_filesets sources_1]
set_property generic {CLK_HZ=100000000} [get_filesets sources_1]

set model_files [list [file join $ec551::rtl data weights.mem] [file join $ec551::rtl data biases.mem]]
add_files -fileset sources_1 $model_files
set_property file_type {Memory Initialization Files} [get_files $model_files]
add_files -fileset constrs_1 [list [file join $ec551::rtl nexys_a7_base.xdc] [file join $ec551::rtl uart_tx.xdc]]
# nexys_a7_base.xdc defines the 100 MHz clock: create_clock -period 10.000.

# UG901 explicitly does not support string parameter overrides through -generic.
# The supported pre-synthesis hook stages data/ beneath the actual run directory.
set_property STEPS.SYNTH_DESIGN.TCL.PRE [file join $ec551::tools_dir pre_synth.tcl] [get_runs synth_1]

set test_sources [lsort [glob -nocomplain [file join $ec551::root tests tb_*.sv]]]
if {[llength $test_sources]} {
    add_files -fileset sim_1 $test_sources
    set sim_data [list [file join $ec551::rtl data samples.mem] [file join $ec551::rtl data scores.mem]]
    add_files -fileset sim_1 $sim_data
    set_property file_type {Memory Initialization Files} [get_files $sim_data]
    set_property include_dirs [list $ec551::rtl] [get_filesets sim_1]
    set_property top tb_npu [get_filesets sim_1]
    set_property -name xsim.elaborate.xelab.more_options -value {-timescale 1ns/1ps -override_timeunit -override_timeprecision} -objects [get_filesets sim_1]
}
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
# Also lets an immediate Open Elaborated Design find data/ in this Tcl session.
cd $ec551::rtl
puts "Created standalone Nexys A7-100T project: $ec551::project_file"
puts "Run tools/run_simulation.bat for all self-checking tests."
puts "Then run tools/build_bitstream.bat for synthesis, routing, timing and DRC checks."
puts "No board has been programmed."
