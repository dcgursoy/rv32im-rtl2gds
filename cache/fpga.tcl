# Places and routes rvp_cached_top on its own ("out of context": no pins, no board) with Vivado, to see what the
# caches cost on an FPGA and how fast the path through them is.
#
#   vivado -mode batch -source cache/fpga.tcl -tclargs period NS out DIR part PART cache DIR
#
# cache is the directory with the RTL of the caches, cache/rtl unless a changed copy is to be tried.
#
# The directives are those of fpga/build.tcl. What is timed is every path from flop or memory to flop or memory;
# the pins have no constraint. It ends with summary.txt in the output directory. A run that misses its clock is
# a result like any other.

set repo [file dirname [file dirname [file normalize [info script]]]]
array set opt [list part xc7a35ticsg324-1L threads 4 cache $repo/cache/rtl]
array set opt $argv
set out [file normalize $opt(out)]
file mkdir $out
cd $out
set_param general.maxThreads $opt(threads)
proc fail {text} { puts "BUILD ERROR: $text"; exit 1 }

# Copied first: Vivado takes a path with a space in it for two files.
file mkdir src
foreach m {pkg alu decode regfile fetch muldiv csr core timer rst_sync sync2 full_top} { lappend files $repo/rtl/rvp_$m.sv }
foreach m {cache_ram icache dcache axi_rd axi_wr cache_sys cached_top} { lappend files $opt(cache)/rvp_$m.sv }
foreach f $files {
  file copy -force $f src/[file tail $f]
  read_verilog -sv src/[file tail $f]
}
set f [open clock.xdc w]
puts $f "create_clock -name clk -period $opt(period) \[get_ports clk_i\]"
close $f
read_xdc clock.xdc

synth_design -top rvp_cached_top -part $opt(part) -mode out_of_context
opt_design -directive Explore
place_design -directive Explore
phys_opt_design -directive Explore
route_design -directive Explore
phys_opt_design -directive Explore
write_checkpoint -force routed.dcp

report_timing_summary -delay_type min_max -max_paths 10 -file timing.rpt
report_utilization -hierarchical -file utilization_hier.rpt
report_utilization -file utilization.rpt
report_route_status -file route.rpt

if {[llength [get_nets -hierarchical -quiet -filter {ROUTE_STATUS == UNROUTED || ROUTE_STATUS == PARTIAL || ROUTE_STATUS == CONFLICTS}]]} { fail "not routed" }
# A read next to a write of other bytes of the same word needs the old bytes (rvp_cache_ram).
set rams [get_cells -hierarchical -filter {REF_NAME =~ RAMB*}]
if {![llength $rams]} { fail "no block RAM" }
foreach r $rams {
  foreach port {A B} {
    if {[get_property WRITE_MODE_$port $r] ne "READ_FIRST" && [llength [get_nets -quiet -of [get_pins -quiet $r/WE${port}*] -filter {TYPE != GROUND}]]} {
      fail "$r port $port is [get_property WRITE_MODE_$port $r]"
    }
  }
}

set setup [get_timing_paths -setup -max_paths 1]
set hold  [get_timing_paths -hold -max_paths 1]
set f [open summary.txt w]
puts $f "part $opt(part)"
puts $f "vivado [version -short]"
puts $f "period_ns $opt(period)"
puts $f "setup_slack_ns [get_property SLACK $setup]"
puts $f "hold_slack_ns [get_property SLACK $hold]"
puts $f "path_ns [get_property DATAPATH_DELAY $setup]"
puts $f "logic_ns [get_property DATAPATH_LOGIC_DELAY $setup]"
puts $f "levels [get_property LOGIC_LEVELS $setup]"
puts $f "from [get_property STARTPOINT_PIN $setup]"
puts $f "to [get_property ENDPOINT_PIN $setup]"
close $f
puts "BUILD DONE"
