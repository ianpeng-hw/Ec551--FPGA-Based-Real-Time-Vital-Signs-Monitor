# Shared path handling. Run from Vivado 2024.1 Tcl, not from Windows cmd.exe.
namespace eval ec551 {
    variable tools_dir [file normalize [file dirname [info script]]]
    variable root [file dirname $tools_dir]
    variable rtl [file join $root rtl]
    variable project_dir [file join $root vivado ppg_integrated]
    variable project_file [file join $project_dir ppg_integrated.xpr]
    variable reports [file join $root vivado reports]
}
proc ec551::check_paths {} {
    variable root
    if {![regexp {^[A-Za-z0-9_:/.-]+$} $root] || [string length $root] > 120} {
        error "Extract the complete bundle to a short ASCII path such as C:/FPGA/EC551_Integrated_Demo. Avoid spaces, parentheses, punctuation, and network paths. Current path: $root"
    }
}
proc ec551::require_file {path} {
    if {![file isfile $path] || [file size $path] == 0} {
        error "Required file is missing or empty: $path"
    }
    return [file normalize $path]
}
proc ec551::check_version {} {
    set actual [version -short]
    if {![string match "2024.1*" $actual]} {
        error "This bundle targets Vivado 2024.1; current version is $actual. Start the Vivado 2024.1 tools."
    }
}
proc ec551::open_existing {} {
    variable project_file
    variable project_dir
    set active [current_project -quiet]
    if {$active ne ""} {
        set active_dir [file normalize [get_property DIRECTORY $active]]
        if {$active_dir ne $project_dir} {
            error "Another project is open. Open a fresh Vivado 2024.1 window before sourcing this bundle. No existing project was closed or modified."
        }
    } else {
        open_project $project_file
    }
    if {[get_property PART [current_project]] ne "xc7a100tcsg324-1"} {
        error "Existing project has the wrong part. Expected xc7a100tcsg324-1."
    }
}
