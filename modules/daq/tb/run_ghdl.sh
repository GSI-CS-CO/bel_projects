#!/usr/bin/env bash
# Compile and run the DAQ testbenches with GHDL.
#
# usage: tb/run_ghdl.sh [path/to/daq.vhd]     (default: ../daq.vhd)
#        TBS="daq_trigger_tb" tb/run_ghdl.sh   (testbenches to run, default: all)
#        WORK=<dir> tb/run_ghdl.sh             (build directory, default: a temp dir)
#        WAVE=1 tb/run_ghdl.sh                 (also write <tb>.ghw into the build dir)
#
# Exit status is non-zero if any testbench fails.
#
# GHDL requires locally static case choices; daq.vhd and daq_chan_reg_logic.vhd use generic based
# addresses as choices (accepted by Quartus). For simulation only, sim copies are made in which the
# address decoder "case unsigned(Adr_from_SCUB_LA) is" blocks are rewritten as if/elsif chains.
set -euo pipefail

TB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DAQ_DIR="$(cd "$TB_DIR/.." && pwd)"
ROOT="$(cd "$DAQ_DIR/../.." && pwd)"
GC="$ROOT/ip_cores/general-cores/modules/genrams"
DAQ_VHD="$(realpath "${1:-$DAQ_DIR/daq.vhd}")"
WORK="${WORK:-$(mktemp -d)}"
mkdir -p "$WORK"
cd "$WORK"

case2if() {
  awk '
    /case unsigned\(Adr_from_SCUB_LA\) is/ { inc = 1; sub(/case unsigned\(Adr_from_SCUB_LA\) is/, "if false then null;"); print; next }
    inc && /^[ \t]*when[ \t]+others[ \t]*=>/ { sub(/when[ \t]+others[ \t]*=>/, "else"); print; next }
    inc && /^[ \t]*when[ \t].*=>/ { sub(/when[ \t]+/, "elsif unsigned(Adr_from_SCUB_LA) = "); sub(/[ \t]*=>/, " then"); print; next }
    inc && /end case;/ { sub(/end case;/, "end if;"); inc = 0; print; next }
    { print }
  ' "$1" > "$2"
}

case2if "$DAQ_DIR/daq_chan_reg_logic.vhd" daq_chan_reg_logic_sim.vhd
case2if "$DAQ_VHD"                        daq_sim.vhd

FLAGS=(--std=08 -frelaxed -fsynopsys --workdir="$WORK")
SRCS=(
  "$GC/genram_pkg.vhd"
  "$GC/memory_loader_pkg.vhd"
  "$GC/xilinx/generic_dpram_split.vhd"
  "$GC/xilinx/generic_dpram_sameclock.vhd"
  "$GC/xilinx/generic_dpram_dualclock.vhd"
  "$GC/xilinx/generic_dpram.vhd"
  "$GC/common/inferred_sync_fifo.vhd"
  "$GC/generic/generic_sync_fifo.vhd"
  "$DAQ_DIR/daq_pkg.vhd"
  "$DAQ_DIR/crc5x16.vhd"
  "$ROOT/modules/aux_functions/div_n.vhd"
  "$DAQ_DIR/Zeitbasis_daq.vhd"
  daq_chan_reg_logic_sim.vhd
  daq_sim.vhd
  "$TB_DIR/daq_hires_tb.vhd"
  "$TB_DIR/daq_trigger_tb.vhd"
  "$TB_DIR/daq_overflow_tb.vhd"
  "$TB_DIR/daq_irqreg_tb.vhd"
)
TBS=(${TBS:-daq_hires_tb daq_trigger_tb daq_overflow_tb daq_irqreg_tb})

for f in "${SRCS[@]}"; do
  ghdl -a "${FLAGS[@]}" -Wno-shared -Wno-hide -Wno-others "$f"
done
echo "build dir: $WORK"
failed=()
for tb in "${TBS[@]}"; do
  echo "=== $tb"
  # fail on unbound components instead of silently simulating open instances
  ghdl -e "${FLAGS[@]}" -Werror=binding "$tb"
  RUN_OPTS=(--assert-level=failure --ieee-asserts=disable-at-0)
  [[ "${WAVE:-0}" != 0 ]] && RUN_OPTS+=(--wave="$WORK/$tb.ghw")
  ghdl -r "${FLAGS[@]}" "$tb" "${RUN_OPTS[@]}" || failed+=("$tb")
done

if ((${#failed[@]})); then
  echo "FAILED: ${failed[*]}"
  exit 1
fi
echo "all testbenches passed: ${TBS[*]}"
