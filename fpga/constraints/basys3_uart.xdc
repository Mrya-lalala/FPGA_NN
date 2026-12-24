# Digilent Basys 3 rev B Master XDC pin map:
# https://github.com/Digilent/Basys3/blob/master/Resources/XDC/Basys3_Master.xdc
set_property PACKAGE_PIN W5 [get_ports clk]
set_property IOSTANDARD LVCMOS33 [get_ports clk]
create_clock -name sys_clk -period 10.000 [get_ports clk]
set_property PACKAGE_PIN U18 [get_ports btnC]
set_property PACKAGE_PIN B18 [get_ports uart_rx_in]
set_property PACKAGE_PIN A18 [get_ports uart_tx_out]
set_property IOSTANDARD LVCMOS33 [get_ports {btnC uart_rx_in uart_tx_out}]

set_property PACKAGE_PIN U16 [get_ports {led[0]}]
set_property PACKAGE_PIN E19 [get_ports {led[1]}]
set_property PACKAGE_PIN U19 [get_ports {led[2]}]
set_property PACKAGE_PIN V19 [get_ports {led[3]}]
set_property PACKAGE_PIN W18 [get_ports {led[4]}]
set_property PACKAGE_PIN U15 [get_ports {led[5]}]
set_property PACKAGE_PIN U14 [get_ports {led[6]}]
set_property PACKAGE_PIN V14 [get_ports {led[7]}]
set_property PACKAGE_PIN W7 [get_ports {seg[0]}]
set_property PACKAGE_PIN W6 [get_ports {seg[1]}]
set_property PACKAGE_PIN U8 [get_ports {seg[2]}]
set_property PACKAGE_PIN V8 [get_ports {seg[3]}]
set_property PACKAGE_PIN U5 [get_ports {seg[4]}]
set_property PACKAGE_PIN V5 [get_ports {seg[5]}]
set_property PACKAGE_PIN U7 [get_ports {seg[6]}]
set_property PACKAGE_PIN U2 [get_ports {an[0]}]
set_property PACKAGE_PIN U4 [get_ports {an[1]}]
set_property PACKAGE_PIN V4 [get_ports {an[2]}]
set_property PACKAGE_PIN W4 [get_ports {an[3]}]
set_property IOSTANDARD LVCMOS33 [get_ports {led[*] seg[*] an[*]}]
set_property PACKAGE_PIN V7 [get_ports dp]
set_property IOSTANDARD LVCMOS33 [get_ports dp]
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]

# Only asynchronous pin -> FIRST synchronizer stage is excluded. The paths
# between the two synchronizer flip-flops remain timed at the system clock.
set_false_path -from [get_ports uart_rx_in] -to [get_pins -hier -filter {NAME =~ */rx_meta_reg/D}]
set_false_path -from [get_ports btnC] -to [get_pins reset_meta_reg/D]
# These outputs have no external clock relationship: UART is sampled using its
# baud rate, and the display/LEDs are observed by a person.
set_false_path -to [get_ports {uart_tx_out led[*] seg[*] an[*] dp}]
