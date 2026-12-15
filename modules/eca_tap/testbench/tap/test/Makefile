# eca_tap + real eca_wb_event under cocotb/GHDL.
#   make                   VARIANT=wt (default): the eca_tap sources in the working tree
#   make VARIANT=orig      unpatched tap, known flaws are expect_fail
#   make VARIANT=framing   framing fix
#   make VARIANT=time      + time FIFO fix
#   make VARIANT=counters  + cnt_drop and cnt_partial
#   make all-variants      every variant in two setups, then a summary; exit 0 only if all green
# The variants are built from the commits that introduced each fix, see prep_variant.sh.
# Knobs: RANDOM_SEEDS="1 2 3", RANDOM_ITERS=1500, TESTCASE=sc03_three_b2b, WAVES=1, REF_<variant>=<git ref>
#        FIFO=real|stub        real: inferred generic_async_fifo + running time (default)
#                              stub: pass-through FIFO + constant time, exact predictions
#        XBAR=1|0              1: two event masters on the real xwb_sdb_crossbar (registered, as top_bar)
#        ECA_FIX=limit3|addr6  simulate with a locally patched copy of eca_wb_event (wr-cores untouched),
#                              see the eca_wb_event defect note in eca_tap_env.py

BEL      := $(abspath ../../../../..)
VARIANTS := orig framing time counters
VARIANT  ?= wt
ECA_FIX  ?=
FIFO     ?= real
XBAR     ?= 1
export VARIANT RANDOM_SEEDS RANDOM_ITERS ECA_FIX FIFO XBAR TIME_WINDOW REF_PHASE_NS REF_PERIOD_PS CAL_MSGS

TAG      := $(VARIANT)-$(FIFO)$(if $(filter 1,$(XBAR)),-xbar)$(if $(ECA_FIX),-eca_$(ECA_FIX))
SRC      := build/$(VARIANT)/src
SIM_BUILD := build/$(TAG)/sim

MODULE              := test_eca_tap
TOPLEVEL            := cocotb_eca_tap
TOPLEVEL_LANG       := vhdl
SIM                 ?= ghdl
COCOTB_RESULTS_FILE := results/$(MODULE)_$(TAG).xml
CUSTOM_COMPILE_DEPS := results $(SRC)/.stamp

GC := $(BEL)/ip_cores/general-cores/modules
ECA := $(BEL)/ip_cores/wr-cores/modules/wr_eca
ifeq ($(ECA_FIX),)
ECA_WB_EVENT := $(ECA)/eca_wb_event.vhd
else
ECA_WB_EVENT := build/eca_fix_$(ECA_FIX)/eca_wb_event.vhd
CUSTOM_COMPILE_DEPS += $(ECA_WB_EVENT)
endif

ifeq ($(FIFO),stub)
FIFO_SOURCES := ../hdl/fifo_stub.vhd
else ifeq ($(FIFO),real)
FIFO_SOURCES := $(GC)/common/gencores_pkg.vhd $(GC)/common/gc_sync_ffs.vhd $(GC)/common/gc_sync_register.vhd \
  $(GC)/genrams/common/inferred_async_fifo.vhd $(GC)/genrams/generic/generic_async_fifo.vhd
SIM_ARGS += -gg_running_time=true
else
$(error FIFO must be real or stub)
endif

ifeq ($(XBAR),1)
XBAR_SOURCES := $(GC)/wishbone/wb_crossbar/sdb_rom.vhd $(GC)/wishbone/wb_crossbar/xwb_crossbar.vhd \
  $(GC)/wishbone/wb_crossbar/xwb_sdb_crossbar.vhd
SIM_ARGS += -gg_xbar=true
endif

# order matters: genram_pkg before wishbone_pkg. wb_skidpad must be there, otherwise the ctrl port is
# unbound and never acks (the ctrl driver times out instead of hanging)
VHDL_SOURCES := \
  $(GC)/genrams/genram_pkg.vhd \
  $(GC)/wishbone/wishbone_pkg.vhd \
  $(GC)/wishbone/wbgenplus/wbgenplus_pkg.vhd \
  $(GC)/wishbone/wb_register/wb_skidpad.vhd \
  $(ECA)/eca_internals_pkg.vhd \
  $(ECA)/eca_sdp.vhd \
  $(ECA_WB_EVENT) \
  $(SRC)/modules/eca_tap/eca_tap_auto_pkg.vhd \
  $(SRC)/modules/eca_tap/eca_tap_auto.vhd \
  $(FIFO_SOURCES) \
  $(SRC)/modules/eca_tap/eca_tap.vhd \
  $(XBAR_SOURCES) \
  ../hdl/cocotb_eca_tap.vhd

COMPILE_ARGS := --std=08 -frelaxed -Wno-hide -Wno-shared
ELAB_ARGS    := --std=08 -frelaxed
SIM_ARGS     += --ieee-asserts=disable
ifeq ($(WAVES),1)
SIM_ARGS     += --wave=results/$(MODULE)_$(TAG).ghw
endif

include $(shell cocotb-config --makefiles)/Makefile.sim

results:
	mkdir -p results

# always run: the script only rewrites files (and .stamp) when their content changed
$(SRC)/.stamp: FORCE
	@./prep_variant.sh $(VARIANT) build/$(VARIANT)/src $(BEL)

FORCE:

$(SRC)/modules/eca_tap/%.vhd: $(SRC)/.stamp
	@true

build/eca_fix_limit3/eca_wb_event.vhd: $(ECA)/eca_wb_event.vhd
	mkdir -p $(@D)
	sed 's/rw_limit <= rw_sent + 7;/rw_limit <= rw_sent + 3; -- ECA_FIX=limit3/' $< > $@
	grep -q "ECA_FIX=limit3" $@

build/eca_fix_addr6/eca_wb_event.vhd: $(ECA)/eca_wb_event.vhd
	mkdir -p $(@D)
	sed 's/constant c_addr1_bits : natural := 5;/constant c_addr1_bits : natural := 6; -- ECA_FIX=addr6/' $< > $@
	grep -q "ECA_FIX=addr6" $@

.PHONY: all-variants clean FORCE
# two setups per variant: exact (FIFO stub, tap driven directly) and realistic (real FIFO, crossbar)
all-variants:
	@rc=0; for v in $(VARIANTS); do \
	  $(MAKE) --no-print-directory VARIANT=$$v FIFO=stub XBAR=0 || rc=1; \
	  $(MAKE) --no-print-directory VARIANT=$$v FIFO=real XBAR=1 || rc=1; done; \
	./summary.py $(foreach v,$(VARIANTS),$(foreach t,stub real-xbar,results/$(MODULE)_$(v)-$(t)$(if $(ECA_FIX),-eca_$(ECA_FIX)).xml)) || rc=1; exit $$rc

clean::
	rm -rf build results __pycache__ $(TOPLEVEL) e~$(TOPLEVEL).o
