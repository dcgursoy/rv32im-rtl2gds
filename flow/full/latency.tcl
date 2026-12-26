# Clock insertion delay per corner in ns: the source latency of the virtual clock in
# rvp_full_top.sdc. Written by scripts/harden.py from the clock report of a signoff run.
# First guess, from no run of this design; the first run replaces it.
array set insertion {
  nom_tt_025C_1v80 0.60
  nom_ss_100C_1v60 1.10
  nom_ff_n40C_1v95 0.40
  min_tt_025C_1v80 0.60
  min_ss_100C_1v60 1.10
  min_ff_n40C_1v95 0.40
  max_tt_025C_1v80 0.60
  max_ss_100C_1v60 1.10
  max_ff_n40C_1v95 0.40
}
