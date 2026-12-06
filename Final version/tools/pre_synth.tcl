# Registered by create_project.tcl for both GUI and batch synthesis.
# AMD UG894: a run hook executes in that run's working directory.
source [file join [file dirname [info script]] common.tcl]
ec551::check_paths
# In the synthesis subprocess, unqualified current_run selects implementation
# and its project-relative DIRECTORY can point at .runs/impl_1. Use the fixed
# bundle layout instead of the subprocess's current_project/current_run objects.
set expected_run_dir [file normalize [file join $ec551::project_dir ppg_integrated.runs synth_1]]
set run_dir [file normalize [pwd]]
if {$run_dir ne $expected_run_dir} {
    error "Unexpected synthesis working directory: $run_dir; expected $expected_run_dir. Model initialization was not attempted."
}
set data_dir [file join $run_dir data]
file mkdir $data_dir
foreach name {weights.mem biases.mem quant_params.vh} {
    set source_path [ec551::require_file [file join $ec551::rtl data $name]]
    set destination [file join $data_dir $name]
    # Only generated files in this synthesis run are replaced.
    file copy -force $source_path $destination
    set source_file [open $source_path rb]
    set source_bytes [read $source_file]
    close $source_file
    set staged_file [open $destination rb]
    set staged_bytes [read $staged_file]
    close $staged_file
    if {$source_bytes ne $staged_bytes} { error "Model staging verification failed: $destination" }
    puts "EC551 model file verified: $source_path -> $destination"
}
