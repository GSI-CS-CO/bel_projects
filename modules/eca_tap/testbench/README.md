# eca_tap testbenches (cocotb + GHDL)

`eca_tap` sits between `top_bar` and the ECA event input `eca_wb_event` and keeps statistics on the
messages that pass (count, deadline minus time as min/max/sum, late count, drop count, partial count). These tests run the
tap against the **real** ECA input and bus components and check every register against a Python model of
the ECA input framing.

| Directory | Device under test | What it checks |
|---|---|---|
| `tap/` | tap + `eca_wb_event`, optionally real time FIFO and real `xwb_sdb_crossbar` with 2 masters | directed framing scenarios, ECA overflow and `cnt_drop`, `cnt_partial`, crossbar hand-over, random traffic, time-sample lag |
| `eb/` | Ethernet frames → `eb_ethernet_slave` → crossbar → tap → full `wr_eca` | the same checks over real Etherbone frames; `eb_tools` drives the real Etherbone tools over `tap0` |
| `eb/tools/` | — | `eb-inject` (correct, partial and multi-message traffic) and `build_tools.sh` (also builds this checkout's `eb-mon`) |
| `eb/hw/` | — | `usb_partial.sh`: the `eb_tools` traffic against a real board |

Details per directory: `tap/README.md`, `eb/README.md`.

## Requirements

GHDL (VHDL-2008, tested with 6.0-dev) and cocotb **1.9.x** (not 2.x). The general-cores, wr-cores and
etherbone-core submodules must be checked out (`./fix-git.sh` or `git submodule update --init --recursive`).

## Source variants

Every test set runs against several versions of the tap, selected with `VARIANT`:

| Variant | Source | Content |
|---|---|---|
| `orig` | parent of the framing commit | the tap before the fixes; known flaws are `expect_fail` |
| `framing` | commit "eca_tap: fixes for misalignment after partial tmsg ..." | word count follows the ECA input; max reset value |
| `time` | commit "eca_tap: keep the time sample fresh ..." | time sample independent of the oscillator offset |
| `counters` | commit "eca_tap: add drop and partial counters ..." | `cnt_drop` at 0x34, `cnt_partial` at 0x38, SDB ABI 1.1; register block regenerated with wbgenplus |
| `wt` (default) | working tree | whatever is being developed, treated as the newest variant |

`tap/test/prep_variant.sh` finds the commits by their subject in the history of `HEAD` and copies the
`modules/eca_tap` sources into `build/<variant>/src`; the working tree is never changed. A variant can be
pinned to any commit with `REF_<variant>=<git ref>`.

```
cd tap/test && make all-variants       # exit 0 only if every variant behaves as expected
cd eb/test  && make all-variants
```

`summary.py` prints one line per result file. cocotb reports an `expect_fail` test that failed as passed,
so "ok" means "behaved as expected".

## Background

The tests were developed in a separate cocotb environment and moved here together with the fixes. The
original analysis of the tap's seven framing flaws and of the drop counter is summarised in the commit
messages of the fixes and in `tap/README.md`. A measurement setup for the `eca_wb_event` buffer defect
(`eca_full`, full ECA with programmed rules) was not moved; the defect itself is pinned by the test
`eca_overflow_content` (see `tap/README.md`).
