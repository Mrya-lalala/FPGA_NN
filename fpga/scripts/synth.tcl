# Run: vivado -mode batch -source fpga/scripts/synth.tcl
# Core-only out-of-context synthesis; no board pins, implementation, or bitstream.
set fpga_root [file normalize [file join [file dirname [info script]] ..]]
set output_dir [file join $fpga_root build synth]
file mkdir $output_dir
cd $output_dir

foreach name {input_lut fc1_weights fc1_biases fc2_weights fc2_biases} {
    set source [file join $fpga_root export ${name}.mem]
    if {![file exists $source]} { error "Missing parameter file: $source" }
    file copy -force $source [file join $output_dir ${name}.mem]
}
create_project -in_memory -part xc7a35tcpg236-1
foreach name {mnist_sync_rom mnist_activation mnist_argmax mnist_core} {
    read_verilog [file join $fpga_root rtl ${name}.v]
}
set constraint_file [file join $output_dir core_clock.xdc]
set channel [open $constraint_file w]
puts $channel {create_clock -name core_clk -period 10.000 [get_ports clk]}
close $channel
read_xdc $constraint_file
synth_design -top mnist_core -part xc7a35tcpg236-1 -mode out_of_context
report_utilization -file utilization.rpt
report_timing_summary -file synthesis_timing.rpt
report_drc -file synthesis_drc.rpt
write_checkpoint -force mnist_core_synth.dcp
puts "Core synthesis complete: $output_dir"
puts "Timing is a synthesis estimate. Placement/routing and board testing remain pending."
