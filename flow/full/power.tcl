# Power at the typical corner from the activity of a gate-level simulation (docs/spec.md section
# 9.1). Run by `scripts/harden.py power`, which sets the RVP_* variables:
#   RVP_LIB, RVP_NETLIST, RVP_SPEF, RVP_SDC    final views of the run
#   RVP_VCD, RVP_SCOPE                         the dump and the path of the netlist in it
read_liberty $::env(RVP_LIB)
read_verilog $::env(RVP_NETLIST)
link_design rvp_full_top
read_sdc $::env(RVP_SDC)
read_spef $::env(RVP_SPEF)
read_vcd -scope $::env(RVP_SCOPE) $::env(RVP_VCD)
puts "=== annotation"
report_activity_annotation
puts "=== power"
report_power -digits 6
puts "=== end"
exit
