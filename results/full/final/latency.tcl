# Clock insertion delay per corner in ns: the source latency of the virtual clock in
# rvp_full_top.sdc. Written by scripts/harden.py from the clock report of a signoff run.
# Run f_p16, period 16.0 ns, utilisation 45.0 %.
array set insertion {
  nom_tt_025C_1v80 1.071
  nom_ss_100C_1v60 1.833
  nom_ff_n40C_1v95 0.748
  min_tt_025C_1v80 1.026
  min_ss_100C_1v60 1.758
  min_ff_n40C_1v95 0.715
  max_tt_025C_1v80 1.129
  max_ss_100C_1v60 1.924
  max_ff_n40C_1v95 0.791
}
