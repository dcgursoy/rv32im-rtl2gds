# Constraints for place and route: the ones of the template, which are LibreLane's own, with one load
# less on a net than the cell library allows (8). After the last repair of the nets the antenna step can still add
# a diode, and a diode counts as a load.
source $::env(SCRIPTS_DIR)/base.sdc
set_max_fanout 7 [current_design]
