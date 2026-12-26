# Timing constraints of rvp_full_top, for implementation and for signoff (docs/spec.md section 9.1).
#
# The clock period comes from the flow (CLOCK_PERIOD). Everything else is stated here, because a
# design with its own constraint file does not get the flow's defaults.
#
# Two clocks: `clk` on the pin and `vclk` for the world outside the macro. Outside registers are
# taken to sit at the end of a clock tree as deep as the one inside, so that a port path has the
# period minus the two I/O budgets for itself. After clock-tree synthesis the flow turns every
# clock into a propagated one, which would drop a network latency from the virtual clock; a source
# latency stays. Its value per corner is the insertion delay measured in the previous signoff run of
# the same configuration (latency.tcl, written by scripts/harden.py, which also checks it).

set period  $::env(CLOCK_PERIOD)
set io      0.2     ;# share of the period that belongs to the outside, on each port
set hold_in 0.3     ;# ns after the clock edge before which no input changes

create_clock -name clk  -period $period [get_ports clk_i]
create_clock -name vclk -period $period

set_clock_uncertainty 0.25 [get_clocks {clk vclk}]
set_clock_transition  0.15 [get_clocks clk]
set_timing_derate -early 0.95
set_timing_derate -late  1.05

# Insertion delay per corner; the implementation steps work at the flow's default corner.
array set insertion {}
source [file join [file dirname [file normalize [info script]]] latency.tcl]
set corner nom_tt_025C_1v80
if { [info exists ::env(_CURRENT_CORNER_NAME)] } { set corner $::env(_CURRENT_CORNER_NAME) }
if { ![info exists insertion($corner)] } { error "no clock insertion delay for corner $corner in latency.tcl" }
set_clock_latency -source $insertion($corner) [get_clocks vclk]
puts "rvp: virtual clock latency $insertion($corner) ns at corner $corner"

# --- Ports ---------------------------------------------------------------------------------------
# The two asynchronous pads end in synchronisers and are the only inputs without a delay.
set async_ports [get_ports {rst_ni irq_ext_i}]
set_false_path -from $async_ports

set data_in [get_ports {imem_req_ready_i imem_rsp_valid_i imem_rsp_rdata_i[*] imem_rsp_err_i
                        dmem_req_ready_i dmem_rsp_valid_i dmem_rsp_rdata_i[*] dmem_rsp_err_i}]
set_input_delay  -max [expr {$io * $period}] -clock vclk $data_in
set_input_delay  -min $hold_in               -clock vclk $data_in
set_output_delay -max [expr {$io * $period}] -clock vclk [all_outputs]
set_output_delay -min 0.0                    -clock vclk [all_outputs]

set_driving_cell -lib_cell sky130_fd_sc_hd__inv_2    -pin Y $data_in
set_driving_cell -lib_cell sky130_fd_sc_hd__inv_2    -pin Y $async_ports
set_driving_cell -lib_cell sky130_fd_sc_hd__clkinv_2 -pin Y [get_ports clk_i]
set_load 0.033442 [all_outputs]                      ;# pF, the input of an inv_16

# --- Electrical limits ---------------------------------------------------------------------------
set_max_transition  0.75 [current_design]
set_max_capacitance 0.2  [current_design]
set_max_fanout      10   [current_design]

# Before clock-tree synthesis the clock is ideal, afterwards it is propagated.
if { [info exists ::env(OPENLANE_SDC_IDEAL_CLOCKS)] && $::env(OPENLANE_SDC_IDEAL_CLOCKS) } {
  unset_propagated_clock [get_clocks clk]
} else {
  set_propagated_clock [get_clocks clk]
}
