# Etherbone path into the ECA, as in monster, under cocotb/GHDL:
#   Ethernet frames -> eb_ethernet_slave -> registered crossbar -> eca_tap -> eca_wb_event -> wr_eca
#   make                       VARIANT=wt (default, working tree), all tests
#   make VARIANT=orig          tap variant: orig | framing | time | counters | wt (see ../../tap/README.md)
#   make all-variants          all tap variants, then a summary
#   make tools-test            eb_tools: real eb-ls/eb-inject/eb-write/eb-mon over tap0 (run tap-setup.sh once)
# Knobs: HWINIT=1 (hardware-like eca_sdp/eca_search copies, see hwinit.py; needed when
#        the eca_wb_event buffer overflows), ECA_FIX=limit3|addr6, TESTCASE=..., WAVES=1, REF_PERIOD_PS
# Do not run two makes in this directory at the same time (GHDL elaborates into the working directory).

BEL  := $(abspath ../../../../..)
GC   := $(BEL)/ip_cores/general-cores/modules
ECA  := $(BEL)/ip_cores/wr-cores/modules/wr_eca
EB   := $(BEL)/ip_cores/etherbone-core/hdl/eb_slave_core
TAPT := ../../tap/test
VARIANTS := orig framing time counters
VARIANT  ?= wt
ECA_FIX  ?=
FIFO := real
export VARIANT ECA_FIX FIFO REF_PERIOD_PS TIME_WINDOW BURSTS MATCH_COUNTS HWINIT TAP TAP_IF EB_TOOLS

TAG := $(VARIANT)$(if $(HWINIT),-hwinit)$(if $(ECA_FIX),-eca_$(ECA_FIX))
SRC := build/$(VARIANT)/src
SIM_BUILD := build/$(TAG)/sim

MODULE              := test_eca_eb
TOPLEVEL            := cocotb_eca_eb
TOPLEVEL_LANG       := vhdl
SIM                 ?= ghdl
COCOTB_RESULTS_FILE := results/$(MODULE)_$(TAG)$(if $(TAP),-tools).xml
CUSTOM_COMPILE_DEPS := results $(SRC)/.stamp $(if $(HWINIT),build/hwinit/eca_sdp.vhd)

ECA_SDP    := $(if $(HWINIT),build/hwinit/eca_sdp.vhd,$(ECA)/eca_sdp.vhd)
ECA_SEARCH := $(if $(HWINIT),build/hwinit/eca_search.vhd,$(ECA)/eca_search.vhd)
ECA_WB_EVENT := $(if $(ECA_FIX),$(TAPT)/build/eca_fix_$(ECA_FIX)/eca_wb_event.vhd,$(ECA)/eca_wb_event.vhd)

VHDL_SOURCES := \
  $(GC)/genrams/genram_pkg.vhd \
  $(GC)/genrams/memory_loader_pkg.vhd \
  $(GC)/wishbone/wishbone_pkg.vhd \
  $(GC)/wishbone/wbgenplus/wbgenplus_pkg.vhd \
  $(GC)/wishbone/wb_register/wb_skidpad.vhd \
  $(GC)/wishbone/wb_register/xwb_register_link.vhd \
  $(GC)/wishbone/wb_slave_adapter/wb_slave_adapter.vhd \
  $(GC)/wishbone/wb_crossbar/sdb_rom.vhd \
  $(GC)/wishbone/wb_crossbar/xwb_crossbar.vhd \
  $(GC)/wishbone/wb_crossbar/xwb_sdb_crossbar.vhd \
  $(GC)/common/gencores_pkg.vhd \
  $(GC)/common/gc_sync_ffs.vhd \
  $(GC)/common/gc_sync_register.vhd \
  $(GC)/genrams/common/inferred_async_fifo.vhd \
  $(GC)/genrams/generic/generic_async_fifo.vhd \
  $(GC)/genrams/xilinx/generic_dpram.vhd \
  $(GC)/genrams/xilinx/generic_dpram_sameclock.vhd \
  $(GC)/genrams/xilinx/generic_dpram_dualclock.vhd \
  $(GC)/genrams/xilinx/generic_dpram_split.vhd \
  $(GC)/genrams/xilinx/generic_simple_dpram.vhd \
  $(BEL)/ip_cores/wr-cores/modules/fabric/wr_fabric_pkg.vhd \
  $(EB)/eb_hdr_pkg.vhd \
  $(EB)/eb_internals_pkg.vhd \
  $(EB)/etherbone_pkg.vhd \
  $(EB)/eb_checksum.vhd \
  $(EB)/eb_cfg_fifo.vhd \
  $(EB)/eb_commit_fifo.vhd \
  $(EB)/eb_eth_rx.vhd \
  $(EB)/eb_eth_tx.vhd \
  $(EB)/eb_ethernet_slave.vhd \
  $(EB)/eb_fifo.vhd \
  $(EB)/eb_pass_fifo.vhd \
  $(EB)/eb_slave_fsm.vhd \
  $(EB)/eb_slave_top.vhd \
  $(EB)/eb_stream_narrow.vhd \
  $(EB)/eb_stream_widen.vhd \
  $(EB)/eb_tag_fifo.vhd \
  $(EB)/eb_tx_mux.vhd \
  $(EB)/eb_wbm_fifo.vhd \
  $(ECA)/eca_internals_pkg.vhd \
  $(ECA)/eca_auto_pkg.vhd \
  $(ECA)/eca_queue_auto_pkg.vhd \
  $(ECA)/eca_tlu_auto_pkg.vhd \
  $(ECA)/eca_ac_wbm_auto_pkg.vhd \
  $(ECA)/eca_pkg.vhd \
  $(ECA)/eca_auto.vhd \
  $(ECA)/eca_queue_auto.vhd \
  $(ECA_SDP) \
  $(ECA)/eca_tdp.vhd \
  $(ECA)/eca_compact.vhd \
  $(ECA)/eca_bitonic_swap.vhd \
  $(ECA)/eca_bitonic_helper.vhd \
  $(ECA)/eca_bitonic.vhd \
  $(ECA)/eca_piso_fifo.vhd \
  $(ECA)/eca_rmw.vhd \
  $(ECA)/eca_free.vhd \
  $(ECA)/eca_data.vhd \
  $(ECA)/eca_scan.vhd \
  $(ECA)/eca_tag_channel.vhd \
  $(ECA)/eca_channel.vhd \
  $(ECA)/eca_adder.vhd \
  $(ECA)/eca_offset.vhd \
  $(ECA)/eca_wr_time.vhd \
  $(ECA)/eca_walker.vhd \
  $(ECA_SEARCH) \
  $(ECA_WB_EVENT) \
  $(ECA)/eca_msi.vhd \
  $(ECA)/eca.vhd \
  $(ECA)/wr_eca.vhd \
  $(SRC)/modules/eca_tap/eca_tap_auto_pkg.vhd \
  $(SRC)/modules/eca_tap/eca_tap_auto.vhd \
  $(SRC)/modules/eca_tap/eca_tap.vhd \
  ../hdl/cocotb_eca_eb.vhd

COMPILE_ARGS := --std=08 -frelaxed -Wno-hide -Wno-shared
ELAB_ARGS    := --std=08 -frelaxed
SIM_ARGS     += --ieee-asserts=disable
ifeq ($(WAVES),1)
SIM_ARGS     += --wave=results/$(MODULE)_$(TAG).ghw
endif

export PYTHONPATH := $(CURDIR)/$(TAPT):$(PYTHONPATH)

include $(shell cocotb-config --makefiles)/Makefile.sim

results:
	mkdir -p results

# always run: the script only rewrites files (and .stamp) when their content changed
$(SRC)/.stamp: FORCE
	@$(TAPT)/prep_variant.sh $(VARIANT) build/$(VARIANT)/src $(BEL)

FORCE:

$(SRC)/modules/eca_tap/%.vhd: $(SRC)/.stamp
	@true

build/hwinit/eca_sdp.vhd build/hwinit/eca_search.vhd: hwinit.py $(ECA)/eca_sdp.vhd $(ECA)/eca_search.vhd
	mkdir -p build/hwinit
	./hwinit.py $(ECA) build/hwinit

.PHONY: all-variants clean FORCE tools tools-test
# eb-mon from this checkout's tools/ and eb-inject, see ../tools/build_tools.sh
tools:
	../tools/build_tools.sh build/tools $(BEL)

tools-test: tools
	$(MAKE) --no-print-directory TAP=1 TESTCASE=eb_tools

all-variants:
	@rc=0; for v in $(VARIANTS); do $(MAKE) --no-print-directory VARIANT=$$v || rc=1; done; \
	$(TAPT)/summary.py $(foreach v,$(VARIANTS),results/$(MODULE)_$(v)$(if $(HWINIT),-hwinit)$(if $(ECA_FIX),-eca_$(ECA_FIX)).xml) || rc=1; exit $$rc

clean::
	rm -rf build results __pycache__ $(TOPLEVEL) e~$(TOPLEVEL).o
