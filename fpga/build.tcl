# Builds the FPGA system with Vivado, from the sources to a bitstream, without a project file.
#
#   vivado -mode batch -source fpga/build.tcl -tclargs board arty_a7_35 hex FILE out DIR mult8 M div8 D
#
#   board    a name in fpga/boards/ (its part is in the table below)
#   hex      the program, 32768 words in $readmemh syntax (scripts/fpga.py makes it)
#   out      directory for reports, checkpoint and bitstream
#   mult8, div8   clock of the system: 100 MHz * mult8 / div8 (fpga/rtl/rvp_fpga_top.sv)
#   btb      entries of the branch target buffer (docs/predictor.md), 0 if it is not given
#   netlist 1     also write the routed netlist and its delays for a simulation
#
# It ends with summary.txt in the output directory, and with an error if anything but the timing is not in
# order: a run that misses its clock is a result like any other, a design rule error is not. A bitstream
# is written only if the timing is met.

set repo [file dirname [file dirname [file normalize [info script]]]]
array set parts {arty_a7_35 xc7a35ticsg324-1L nexys_a7_100 xc7a100tcsg324-1}
array set opt {board arty_a7_35 netlist 0 threads 4 btb 0}
array set opt $argv
set out [file normalize $opt(out)]
file mkdir $out
file copy -force $opt(hex) $out/program.hex
cd $out
set_param general.maxThreads $opt(threads)

proc fail {text} { puts "BUILD ERROR: $text"; exit 1 }

# --- Sources --------------------------------------------------------------------------------------
# Copied into the output directory first: Vivado takes a path with a space in it for two files.
file mkdir src
set files [list $repo/fpga/boards/$opt(board).xdc $repo/fpga/boards/timing.xdc]
foreach m {pkg alu decode regfile btb fetch muldiv csr core timer rst_sync sync2 full_top} { lappend files $repo/rtl/rvp_$m.sv }
foreach m {ram uart_tx start sys top} { lappend files $repo/fpga/rtl/rvp_fpga_$m.sv }
foreach f $files {
  set copy src/[file tail $f]
  file copy -force $f $copy
  if {[file extension $f] eq ".sv"} { read_verilog -sv $copy }
}
read_mem program.hex
read_xdc src/$opt(board).xdc
read_xdc src/timing.xdc

# --- Implementation -------------------------------------------------------------------------------
synth_design -top rvp_fpga_top -part $parts($opt(board)) \
  -generic MULT8=$opt(mult8) -generic DIV8=$opt(div8) -generic RAM_INIT=program.hex -generic BTB_ENTRIES=$opt(btb)
write_checkpoint -force synth.dcp
opt_design -directive Explore
place_design -directive Explore
phys_opt_design -directive Explore
route_design -directive Explore
phys_opt_design -directive Explore
write_checkpoint -force routed.dcp

# --- Reports --------------------------------------------------------------------------------------
report_timing_summary -delay_type min_max -max_paths 10 -file timing.rpt
report_utilization -hierarchical -file utilization_hier.rpt
report_utilization -file utilization.rpt
report_drc -file drc.rpt
report_methodology -file methodology.rpt
report_route_status -file route.rpt
report_clocks -file clocks.rpt
# No power report: without the activity of a running program Vivado takes the system for one that is nearly
# always in reset, and gives the block RAMs no power at all.

# --- Checks ---------------------------------------------------------------------------------------
set setup [get_timing_paths -setup -max_paths 1]
set hold  [get_timing_paths -hold -max_paths 1]
set wns [get_property SLACK $setup]
set whs [get_property SLACK $hold]
# Worst pulse width slack: the seventh group of the design timing summary.
set f [open timing.rpt]; set text [read $f]; close $f
if {![regexp {WNS\(ns\)[^\n]*WPWS\(ns\)[^\n]*\n[-\s]+\n\s*([^\n]+)\n} $text -> row]} { fail "no timing summary" }
set wpws [lindex $row 8]
if {abs([lindex $row 0] - $wns) > 0.0011 || abs([lindex $row 4] - $whs) > 0.0011} { fail "the timing summary has other slacks: $row" }
foreach c {no_clock constant_clock pulse_width_clock unconstrained_internal_endpoints multiple_clock generated_clocks loops partial_input_delay partial_output_delay latch_loops} {
  if {![regexp "checking $c \\((\\d+)\\)" $text -> n]} { fail "check_timing has no line for $c" }
  if {$n != 0} { fail "check_timing: $c $n" }
}
set unrouted [llength [get_nets -hierarchical -quiet -filter {ROUTE_STATUS == UNROUTED || ROUTE_STATUS == PARTIAL || ROUTE_STATUS == CONFLICTS || ROUTE_STATUS == ANTENNAS}]]
if {$unrouted} { fail "$unrouted nets are not routed" }
# The write port has to return the old word (rvp_fpga_ram).
set rams [get_cells -hierarchical -filter {REF_NAME =~ RAMB*}]
if {![llength $rams]} { fail "no block RAM" }
foreach r $rams {
  foreach port {A B} {
    if {[get_property WRITE_MODE_$port $r] ne "READ_FIRST" && [llength [get_nets -quiet -of [get_pins -quiet $r/WE${port}*] -filter {TYPE != GROUND}]]} {
      fail "$r port $port is [get_property WRITE_MODE_$port $r]"
    }
  }
}
set errors [get_drc_violations -quiet -filter {SEVERITY == Error || SEVERITY == "Critical Warning"}]
if {[llength $errors]} { fail "design rules: $errors" }

proc violations {objects} {
  set n [dict create]
  foreach v $objects { dict incr n "[get_property CHECK $v] ([get_property SEVERITY $v])" }
  set text {}
  foreach {k c} [lsort -stride 2 $n] { lappend text "$k x $c" }
  return [expr {[llength $text] ? [join $text ", "] : "none"}]
}

proc cell {row} {
  # The "Used" column of one row of the utilisation report.
  global use
  if {![regexp "\\|\\s*$row\\s*\\|\\s*(\[\\d.\]+)\\s*\\|\[^\\n\]*?(\[<\\d.\]+)\\s*\\|\\s*\\n" $use -> n pct]} { fail "utilisation: no row $row" }
  return "$n ($pct %)"
}
set f [open utilization.rpt]; set use [read $f]; close $f

set mhz [expr {100.0 * $opt(mult8) / $opt(div8)}]
set met [expr {$wns >= 0 && $whs >= 0 && $wpws >= 0}]
set f [open summary.txt w]
puts $f "board $opt(board)"
puts $f "part $parts($opt(board))"
puts $f "vivado [version -short]"
puts $f "clock_mhz [format %.3f $mhz]"
puts $f "period_ns [format %.3f [expr {1000.0 / $mhz}]]"
puts $f "met $met"
puts $f "setup_slack_ns $wns"
puts $f "hold_slack_ns $whs"
puts $f "pulse_width_slack_ns $wpws"
puts $f "slowest_path_ns [get_property DATAPATH_DELAY $setup]"
puts $f "slowest_path_logic_ns [get_property DATAPATH_LOGIC_DELAY $setup]"
puts $f "slowest_path_levels [get_property LOGIC_LEVELS $setup]"
puts $f "slowest_path_from [get_property STARTPOINT_PIN $setup]"
puts $f "slowest_path_to [get_property ENDPOINT_PIN $setup]"
puts $f "luts [cell {Slice LUTs\*?}]"
puts $f "flops [cell {Slice Registers}]"
puts $f "bram36 [cell {Block RAM Tile}]"
puts $f "dsp [cell {DSPs}]"
puts $f "drc [violations [get_drc_violations -quiet]]"
puts $f "methodology [violations [get_methodology_violations -quiet]]"
close $f

if {$opt(netlist)} {
  write_verilog -force -mode timesim -sdf_anno false netlist.v
  write_sdf -force -process_corner slow netlist_slow.sdf
  write_sdf -force -process_corner fast netlist_fast.sdf
}
if {$met} { write_bitstream -force rvp.bit }
puts "BUILD DONE met=$met"
