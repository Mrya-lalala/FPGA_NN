# Invoked by vivado_simulate.py after asset validation and staging.
# Build directory and optional run-simulation flag are passed through -tclargs.
proc main {} {
    global argv
    set fpga_root [file normalize [file join [file dirname [info script]] ..]]
    set build_root [file normalize [lindex $argv 0]]
    set run_simulation [lindex $argv 1]
    set assets [file join $build_root assets]
    set project_name mnist_basys3
    set project_dir [file join $build_root $project_name]
    set project_file [file join $project_dir ${project_name}.xpr]
    set target_part xc7a35tcpg236-1
    if {[llength [get_parts -quiet $target_part]] == 0} {
        error "Basys 3 part $target_part is unavailable. Install Artix-7 device support."
    }
    if {![file exists [file join $assets generated_vectors.vh]]} {
        error "Missing validated assets. Run fpga/scripts/vivado_simulate.py."
    }
    if {[file exists $project_file]} {
        open_project $project_file
        if {[get_property PART [current_project]] ne $target_part} {
            error "Existing project targets a different part. Use a separate build directory."
        }
    } else {
        create_project $project_name $project_dir -part $target_part
    }
    set_property target_language Verilog [current_project]
    set_property simulator_language Mixed [current_project]
    set_property target_simulator XSim [current_project]
    set_param general.maxThreads 4

    foreach name {mnist_sync_rom mnist_activation mnist_argmax mnist_core} {
        add_missing_file sources_1 [file join $fpga_root rtl ${name}.v]
    }
    foreach name {input_lut fc1_weights fc1_biases fc2_weights fc2_biases} {
        set path [file join $assets ${name}.mem]
        add_missing_file sources_1 $path
        set_property file_type {Memory Initialization Files} [get_files [list $path]]
    }
    set_property top mnist_core [get_filesets sources_1]

    add_missing_file sim_1 [file join $fpga_root tb tb_mnist_core.sv]
    add_missing_file sim_1 [file join $assets generated_vectors.vh]
    foreach name {pixels fc1_accumulators hidden scores predictions} {
        set path [file join $assets ${name}.mem]
        add_missing_file sim_1 $path
        set_property file_type {Memory Initialization Files} [get_files [list $path]]
    }
    set_property top tb_mnist_core [get_filesets sim_1]
    set_property include_dirs [list $assets] [get_filesets sim_1]

    if {[llength [get_filesets -quiet sim_arithmetic]] == 0} {
        create_fileset -simset sim_arithmetic
    }
    set_property SOURCE_SET sources_1 [get_filesets sim_arithmetic]
    add_missing_file sim_arithmetic [file join $fpga_root tb tb_mnist_arithmetic.sv]
    set_property top tb_mnist_arithmetic [get_filesets sim_arithmetic]

    file mkdir [file join $build_root waveforms]
    foreach simset {sim_arithmetic sim_1} top {tb_mnist_arithmetic tb_mnist_core} {
        set_property xsim.simulate.runtime all [get_filesets $simset]
        set_property xsim.elaborate.debug_level all [get_filesets $simset]
        set script [file join $build_root run_${top}.tcl]
        set wave_config [file join $build_root waveforms ${top}.wcfg]
        set channel [open $script w]
        puts $channel {if {[llength [get_wave_configs]] == 0} { create_wave_config }}
        if {$simset eq "sim_1"} {
            set signals {clk rst pixel_data pixel_valid pixel_ready image_ready start busy done predicted_digit}
            foreach name $signals {
                puts $channel [list add_wave /${top}/${name}]
                puts $channel [list log_wave /${top}/${name}]
            }
            foreach name {state layer neuron input_index weight_address pixels_received load_pending operand weight product accumulator hidden_value mem_valid product_valid product_last hidden_commit score_commit} {
                puts $channel [list add_wave /${top}/dut/${name}]
                puts $channel [list log_wave /${top}/dut/${name}]
            }
        } else {
            foreach name {clk accumulator hidden rst clear valid index score best_digit best_score} {
                puts $channel [list add_wave /${top}/${name}]
                puts $channel [list log_wave /${top}/${name}]
            }
        }
        puts $channel [list save_wave_config $wave_config]
        puts $channel {run all}
        close $channel
        set sim_dir [file join $project_dir ${project_name}.sim $simset behav xsim]
        file mkdir $sim_dir
        file copy -force $script [file join $sim_dir [file tail $script]]
        set_property xsim.simulate.custom_tcl [file tail $script] [get_filesets $simset]
        update_compile_order -fileset $simset
    }
    current_fileset -simset [get_filesets sim_1]
    puts "PASS project creation: $project_file"

    if {$run_simulation} {
        foreach simset {sim_arithmetic sim_1} top {tb_mnist_arithmetic tb_mnist_core} {
            puts "Running Vivado XSim fileset $simset, top $top"
            # XSim launch properties are read from the active simulation set.
            current_fileset -simset [get_filesets $simset]
            launch_simulation -simset $simset -mode behavioral
            set sim_dir [file join $project_dir ${project_name}.sim $simset behav xsim]
            set log_file [file join $sim_dir simulate.log]
            if {![file exists $log_file]} {
                error "Expected simulation log not found: $log_file"
            }
            set channel [open $log_file r]
            set output [read $channel]
            close $channel
            if {[string first "PASS ${top}:" $output] < 0} {
                error "Simulation did not reach the $top PASS summary; see $log_file"
            }
            puts "PASS verified $top: $log_file"
            close_sim
        }
        current_fileset -simset [get_filesets sim_1]
        puts "PASS Vivado project simulation suite: arithmetic and all exported core vectors"
    }
    close_project
}

proc add_missing_file {fileset path} {
    set path [file normalize $path]
    if {[lsearch -exact [get_files -quiet -of_objects [get_filesets $fileset]] $path] < 0} {
        add_files -fileset $fileset -norecurse [list $path]
    }
}

if {[catch {main} message options]} {
    puts stderr "ERROR: $message"
    if {[dict exists $options -errorinfo]} { puts stderr [dict get $options -errorinfo] }
    exit 1
}
exit 0
