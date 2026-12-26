# Read by the flow's post-route timing step at every corner (STA_EXTRA_CORNER_TCL_FILE): the worst
# setup and hold paths of each class, because the worst path of the design may be a port path whose
# slack depends on the I/O budget (docs/spec.md section 9.1). `reset` is recovery and removal: from
# the reset synchroniser to the reset pin of every register.
set class_in   [all_inputs -no_clocks]
set class_out  [all_outputs]
set class_from [all_registers -clock_pins]
set class_to   [all_registers -data_pins]
set class_rst  [all_registers -async_pins]
puts "%OL_CREATE_REPORT classes.rpt"
foreach {name from to} [list r2r $class_from $class_to in2r $class_in $class_to r2out $class_from $class_out in2out $class_in $class_out reset $class_from $class_rst] {
  foreach delay {max min} {
    puts "=== class $name $delay"
    report_checks -path_delay $delay -from $from -to $to -unique_paths_to_endpoint -group_path_count 5 \
      -fields {slew cap input net fanout} -format full_clock_expanded
  }
}
puts "%OL_END_REPORT"
