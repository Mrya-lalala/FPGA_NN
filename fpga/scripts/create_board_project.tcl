# Invoked by board.py; all paths derive from this script or staged build assets.
proc add_source {fileset path} {
    set path [file normalize $path]
    if {[lsearch -exact [get_files -quiet -of_objects [get_filesets $fileset]] $path] < 0} {
        add_files -fileset $fileset -norecurse [list $path]
    }
}

proc main {} {
    global argv
    set root [file normalize [file join [file dirname [info script]] ..]]
    set build [file normalize [lindex $argv 0]]
    set action [lindex $argv 1]
    set assets [file join $build assets]
    set name mnist_uart_basys3
    set project_dir [file join $build $name]
    set project_file [file join $project_dir ${name}.xpr]
    set part xc7a35tcpg236-1
    if {[llength [get_parts -quiet $part]] == 0} { error "Install Artix-7 support for $part" }
    if {[file exists $project_file]} {
        open_project $project_file
        if {[get_property PART [current_project]] ne $part} { error "Wrong part in existing board project" }
    } else { create_project $name $project_dir -part $part }
    set_param general.maxThreads 4
    set_property target_language Verilog [current_project]
    set_property target_simulator XSim [current_project]
    foreach module {mnist_sync_rom mnist_activation mnist_argmax mnist_core uart_rx uart_tx mnist_uart basys3_top} {
        add_source sources_1 [file join $root rtl ${module}.v]
    }
    foreach memory {input_lut fc1_weights fc1_biases fc2_weights fc2_biases} {
        set path [file join $assets ${memory}.mem]
        add_source sources_1 $path
        set_property file_type {Memory Initialization Files} [get_files [list $path]]
    }
    add_source constrs_1 [file join $root constraints basys3_uart.xdc]
    set_property top basys3_top [get_filesets sources_1]
    update_compile_order -fileset sources_1
    foreach simset {sim_uart sim_arithmetic sim_core sim_1} top {tb_uart tb_mnist_arithmetic tb_mnist_core tb_basys3_uart} {
        if {[llength [get_filesets -quiet $simset]] == 0} { create_fileset -simset $simset }
        set_property SOURCE_SET sources_1 [get_filesets $simset]
        add_source $simset [file join $root tb ${top}.sv]
        add_source $simset [file join $assets generated_vectors.vh]
        foreach memory {pixels fc1_accumulators hidden scores predictions} {
            set path [file join $assets ${memory}.mem]
            add_source $simset $path
            set_property file_type {Memory Initialization Files} [get_files [list $path]]
        }
        set_property top $top [get_filesets $simset]
        set_property include_dirs [list $assets] [get_filesets $simset]
        set_property xsim.simulate.runtime all [get_filesets $simset]
        set_property xsim.elaborate.debug_level typical [get_filesets $simset]
        set script [file join $build run_${top}.tcl]
        set channel [open $script w]
        puts $channel {if {[llength [get_wave_configs]] == 0} { create_wave_config }}
        if {$top eq "tb_basys3_uart"} { set signals {clk btnC uart_rx_in uart_tx_out led seg an dp} }
        if {$top eq "tb_uart"} { set signals {clk rst rx rx_data rx_valid framing_error tx tx_data tx_valid tx_ready} }
        if {$top eq "tb_mnist_core"} { set signals {clk rst start busy done predicted_digit pixel_valid pixel_ready image_ready} }
        if {$top eq "tb_mnist_arithmetic"} { set signals {clk rst accumulator hidden valid index score best_digit} }
        foreach signal $signals {
            puts $channel [list add_wave /${top}/${signal}]
            puts $channel [list log_wave /${top}/${signal}]
        }
        puts $channel [list save_wave_config [file join $build ${top}.wcfg]]
        puts $channel {run all}
        close $channel
        # XSim's Windows batch wrapper does not quote -tclbatch paths with spaces.
        # Stage the script in its simulation working directory and use a basename.
        set sim_dir [file join $project_dir ${name}.sim $simset behav xsim]
        file mkdir $sim_dir
        file copy -force $script [file join $sim_dir [file tail $script]]
        set_property xsim.simulate.custom_tcl [file tail $script] [get_filesets $simset]
        update_compile_order -fileset $simset
    }
    current_fileset -simset [get_filesets sim_1]
    puts "PASS board project creation: $project_file"
    if {$action ne "create"} {
        foreach simset {sim_uart sim_arithmetic sim_core sim_1} top {tb_uart tb_mnist_arithmetic tb_mnist_core tb_basys3_uart} {
            current_fileset -simset [get_filesets $simset]
            launch_simulation -simset $simset -mode behavioral
            set logfile [file join $project_dir ${name}.sim $simset behav xsim simulate.log]
            set channel [open $logfile r]; set output [read $channel]; close $channel
            if {[string first "PASS ${top}:" $output] < 0} { error "Missing $top PASS in $logfile" }
            close_sim
            puts "PASS verified $top"
        }
        current_fileset -simset [get_filesets sim_1]
        puts "PASS board simulation suite"
    }
    if {$action eq "build"} {
        reset_run synth_1
        launch_runs synth_1 -jobs 4
        wait_on_run synth_1
        if {![string match {*Complete*} [get_property STATUS [get_runs synth_1]]]} { error "Board synthesis failed" }
        launch_runs impl_1 -to_step write_bitstream -jobs 4
        wait_on_run impl_1
        if {![string match {*write_bitstream Complete*} [get_property STATUS [get_runs impl_1]]]} {
            error "Board implementation/bitstream failed: [get_property STATUS [get_runs impl_1]]"
        }
        open_run impl_1
        report_utilization -file [file join $build board_utilization.rpt]
        report_timing_summary -file [file join $build board_timing.rpt]
        report_drc -file [file join $build board_drc.rpt]
        report_cdc -file [file join $build board_cdc.rpt]
        set setup_paths [get_timing_paths -delay_type max -max_paths 1]
        set hold_paths [get_timing_paths -delay_type min -max_paths 1]
        if {[llength $setup_paths]==0 || [llength $hold_paths]==0} { error "Missing routed timing paths" }
        set setup [get_property SLACK $setup_paths]
        set hold [get_property SLACK $hold_paths]
        if {$setup < 0 || $hold < 0} { error "Routed timing failed: setup=$setup hold=$hold" }
        if {[llength [get_drc_violations -quiet -filter {SEVERITY == Error}]] > 0} { error "DRC errors remain" }
        set bitfile [file join $project_dir ${name}.runs impl_1 basys3_top.bit]
        if {![file exists $bitfile]} { error "Missing bitstream: $bitfile" }
        file copy -force $bitfile [file join $build basys3_top.bit]
        write_checkpoint -force [file join $build basys3_top_routed.dcp]
        puts "PASS board implementation: setup_slack=$setup hold_slack=$hold"
        puts "PASS board bitstream: [file join $build basys3_top.bit]"
    }
    close_project
}
if {[catch {main} message options]} {
    puts stderr "ERROR: $message"
    if {[dict exists $options -errorinfo]} { puts stderr [dict get $options -errorinfo] }
    exit 1
}
exit 0
