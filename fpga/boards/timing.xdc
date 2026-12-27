# Timing and configuration, the same for every board. The clock of the system is derived from the MMCM.
create_clock -name clk100 -period 10.000 [get_ports clk100_i]

# The button and the lock signal go through the two-flop synchroniser in rvp_fpga_start and nowhere else.
set_false_path -to [get_pins u_sys/u_start/sync_q_reg[0]/D]
# A serial line at 115,200 baud and LEDs: no clock on the board samples them.
set_false_path -to [get_ports {uart_tx_o led_o[*]}]

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
