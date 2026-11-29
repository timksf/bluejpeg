# BSVTools project for the BlueJPEG encoder and its PA200T test design.
#   make sim                                    Bluesim test, RUN_TEST selects test/<RUN_TEST>.bsv (default TestBlueJPEG)
#   make sim RUN_TEST=TestJpegSystem            pattern ROM -> encoder -> UART, checked against the C++ reference
#   make rom                                    regenerate rom/pattern_192x192.mem from assets/sample_192x192.bmp
#   make csr_docs                               regenerate docs/registers.md from the encoder register map
#   make bitstream                              PA200T bitstream via BSVTools vivado_tcl (src/fpga/pa200t/script/synth.tcl)
#   make bitstream SYNTH=ooc TOP_MODULE=mkBlueJPEGTop_1920_12   out-of-context synthesis of a core variant (src/synth)
#   make bitstream SYSTEM=cam                   PA200T camera -> JPEG -> UDP design, VGA (src/fpga/pa200t_cam)

ifeq ($(SYSTEM),udp)
UDP_MEMORY      ?= mig
ifeq ($(UDP_DEMO_200),1)
ifneq ($(UDP_MEMORY),mig)
$(error UDP_DEMO_200 requires UDP_MEMORY=mig)
endif
endif
MAIN_MODULE      := fpga/pa200t_udp/PA200T_UDP_JPEG
TOP_MODULE       ?= mkPA200T_UDP_JPEG_Top
PROJECT_NAME     := BlueJPEG_PA200T_UDP
SCRIPT           := $(CURDIR)/src/fpga/pa200t_udp/script/synth.tcl
endif

# camera system: VGA by default, TOP_MODULE=mkPA200T_CAM_JPEG_Top1080 takes 1920 pixel lines with the encoder at 200 MHz
ifeq ($(SYSTEM),cam)
MAIN_MODULE      := fpga/pa200t_cam/PA200T_CAM_JPEG
TOP_MODULE       ?= mkPA200T_CAM_JPEG_Top
PROJECT_NAME     := BlueJPEG_PA200T_CAM$(if $(filter mkPA200T_CAM_JPEG_Top1080,$(TOP_MODULE)),_1080)
SCRIPT           := $(CURDIR)/src/fpga/pa200t_cam/script/synth.tcl
endif

ifeq ($(SYNTH),ooc)
MAIN_MODULE      := synth/SynthTest
TOP_MODULE       ?= mkBlueJPEGTop_1920_12
PROJECT_NAME     := $(TOP_MODULE)_ooc
SCRIPT           := $(CURDIR)/src/synth/script/synth_ooc.tcl
endif

PROJECT_NAME     ?= BlueJPEG_PA200T
MAIN_MODULE      ?= fpga/pa200t/PA200T_JPEG
TOP_MODULE       ?= mkPA200T_JPEG_Top
TESTBENCH_MODULE := mkTestbench
TESTBENCH_FILE   := test/Testbench.bsv
IGNORE_MODULES   := mkTestbench mkTestsMainTest
TEST_DIR         := $(CURDIR)/test
RUN_TEST         ?= TestBlueJPEG
BSV_TOOLS        ?= $(abspath ../dep/BSVTools)
PART             := xc7a200tfbg484-2
SCRIPT           ?= $(CURDIR)/src/fpga/pa200t/script/synth.tcl

BUILDDIR ?= build/$(if $(filter VERILOG,$(SIM_TYPE)),$(PROJECT_NAME)$(if $(filter udp,$(SYSTEM)),_$(UDP_MEMORY)$(if $(filter 1,$(UDP_DEMO_200)),_200)),$(RUN_TEST))

ASSETS_DIR := $(abspath ../assets)
ROM_DIR    := $(CURDIR)/rom
ROM_FILES  := $(wildcard $(ROM_DIR)/*.mem $(ROM_DIR)/*.hex)

VIVADO_ADD_PARAMS :=
CONSTRAINT_FILES  :=
EXTRA_BSV_LIBS    := $(addprefix $(CURDIR)/src/,encoder system system_udp system_cam synth fpga/common fpga/pa200t fpga/pa200t_udp fpga/pa200t_cam) $(TEST_DIR)/bdpi
EXTRA_LIBRARIES   := png X11 z pthread
RUN_FLAGS         :=

EXTRA_FLAGS := -D "RUN_TEST=$(RUN_TEST)" -D "TESTNAME=mk$(RUN_TEST)"
EXTRA_FLAGS += -show-schedule -D "BSV_TIMESCALE=1ns/1ps" -aggressive-conditions
EXTRA_FLAGS += -D ASSETS_DIR=\"$(ASSETS_DIR)\"
# the camera register maps (receiver statistics, SCCB) need more elaboration steps than the default
EXTRA_FLAGS += -steps-max-intervals 120

ifeq ($(UDP_TEST_1080P),1)
EXTRA_FLAGS += -D UDP_TEST_1080P
endif

ifeq ($(SYSTEM),udp)
ifeq ($(UDP_DEMO_200),1)
EXTRA_FLAGS += -D UDP_DEMO_200
endif
ifeq ($(UDP_MEMORY),bram)
EXTRA_FLAGS += -D UDP_USE_BRAM
else ifeq ($(UDP_MEMORY),mig)
VERILOGDIR_EXTRAS += $(CURDIR)/src/fpga/pa200t_udp/ip/mig_wrapper.v
else
$(error UDP_MEMORY must be mig or bram)
endif
endif

# Bluesim only: C++ reference models (test/bdpi) and image I/O
CXX_NO_OPT := 1
EXTRA_FLAGS += -I $(TEST_DIR)/bdpi -I $(abspath ../sw) -I $(abspath ../dep/BlueSY/src) -I $(abspath ../dep/CImg)
EXTRA_FLAGS += -Xc++ -std=c++23 -D cimg_use_png

# Technology cells and Xilinx primitives (bluetech), first on the path so their packages win over any
# older copies. BlueJ, bluemipi and bluei2c find it through libraries/bluetech.
TECH := xilinx/series7
include $(CURDIR)/libraries/bluetech/BlueTech.mk

# BlueLib has no include guard and is pulled in by BlueAXI.mk, bluetech is included above
include $(filter-out $(CURDIR)/libraries/bluelib/% $(CURDIR)/libraries/bluetech/%,$(wildcard $(CURDIR)/libraries/*/*.mk))

# Transitional: BlueJ still imports BSCANE2 and BUFGCE from bluexlnx. Last on the path, so bluetech's
# packages of the same name win. Remove once BlueJ imports bluetech.
EXTRA_BSV_LIBS += $(abspath ../dep/bluexlnx/src)

# BSC builds C objects next to their sources, so compile copies inside the build directory.
# This keeps the tree clean and lets several test builds run in parallel.
# BlueJ's JTAG socket model is only needed when simulating the JTAG path, which no test does.
C_FILES   :=
CSRC_DIR  := $(abspath $(BUILDDIR))/csrc
BDPI_SRCS := $(wildcard $(TEST_DIR)/bdpi/*.cpp)
CPP_FILES := $(addprefix $(CSRC_DIR)/,$(notdir $(BDPI_SRCS)))

$(shell mkdir -p $(BUILDDIR))
include $(BSV_TOOLS)/scripts/rules.mk

$(CSRC_DIR)/%.cpp: $(TEST_DIR)/bdpi/%.cpp
	@mkdir -p $(dir $@)
	@cp $< $@

# The simulator runs in the build directory and loads ROM images from there.
$(BUILDDIR)/%.mem: $(ROM_DIR)/%.mem
	@mkdir -p $(dir $@)
	@cp $< $@

$(BUILDDIR)/%.hex: $(ROM_DIR)/%.hex
	@mkdir -p $(dir $@)
	@cp $< $@

$(BUILDDIR)/$(OUTFILE): $(CPP_FILES) $(addprefix $(BUILDDIR)/,$(notdir $(ROM_FILES)))

.PHONY: bitstream rom csr_docs
bitstream:
	$(MAKE) --no-print-directory SIM_TYPE=VERILOG vivado_tcl

rom:
	$(MAKE) --no-print-directory sim RUN_TEST=TestGenPatternRom
	cp build/TestGenPatternRom/pattern_192x192.gen $(ROM_DIR)/pattern_192x192.mem

csr_docs:
	$(MAKE) --no-print-directory sim RUN_TEST=DocRegisters
	{ printf '# Register map\n\nByte offsets, one table entry per 32-bit word. Generated from `hdl/src/encoder/BlueJPEGRegs.bsv`\nwith `make -C hdl csr_docs`.\n\n'; cat build/DocRegisters/registers.md; } > ../docs/registers.md
