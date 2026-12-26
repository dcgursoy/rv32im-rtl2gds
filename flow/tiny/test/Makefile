# The shuttle's test Makefile with this project's files: "make" runs the RTL, "make GATES=yes" the
# netlist in gate_level_netlist.v, which the shuttle's build puts there. "make GATES=yes SDF=FILE"
# adds the delays of the layout from that file (typical corner).
SIM ?= icarus
FST ?= -fst
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(PWD)/../src
PROJECT_SOURCES = $(shell sed -n 's/^    - "\(.*\)"/\1/p' $(PWD)/../info.yaml)

COMPILE_ARGS += -g2012

ifneq ($(GATES),yes)

SIM_BUILD        = sim_build/rtl
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))

else

SIM_BUILD        = sim_build/gl
COMPILE_ARGS    += -DGL_TEST -DFUNCTIONAL -DSIM
PDK ?= ihp-sg13cmos5l
PDK_CELL_PREFIX = $(patsubst ihp-%,%,$(PDK))
PDK_LIBS_REF = $(PDK_ROOT)/$(PDK)/libs.ref
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_io/verilog/$(PDK_CELL_PREFIX)_io.v
VERILOG_SOURCES += $(wildcard $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_udp.v)
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_stdcell.v
VERILOG_SOURCES += $(PWD)/gate_level_netlist.v
ifneq ($(SDF),)
SIM_BUILD        = sim_build/sdf
# Without -ginterconnect Icarus Verilog leaves out the delays of the wires and only says so in the log.
COMPILE_ARGS    += -gspecify -ginterconnect -Ttyp -DSDF_FILE=\"$(SDF)\"
endif

endif

COMPILE_ARGS    += -I$(SRC_DIR)
VERILOG_SOURCES += $(PWD)/spi_flash_model.sv $(PWD)/spi_psram_model.sv $(PWD)/tb.v
TOPLEVEL = tb
COCOTB_TEST_MODULES = test

include $(shell cocotb-config --makefiles)/Makefile.sim
