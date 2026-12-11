# eca_tap cocotb tests

Tests `modules/eca_tap` in front of the real ECA event input `eca_wb_event` (wr-cores), for every source
variant (see `../README.md`):

| Variant | Content |
|---|---|
| `orig` | the tap before the fixes |
| `framing` | framing follows the ECA input; max resets to the most negative value |
| `time` | + fresher time sample, independent of the board's oscillator offset |
| `counters` | + `cnt_drop` (0x34) and `cnt_partial` (0x38) registers, clear b4/b5, SDB ABI minor 0→1 |
| `wt` | the working tree (default) |

## Run

cocotb 1.9.2 and GHDL 6.0-dev (VHDL-2008):

```
cd modules/eca_tap/testbench/tap/test
make                       # working tree, FIFO=real XBAR=1
make all-variants          # every variant in two setups, then a summary; exit 0 only if all green.
                           # Setups: FIFO=stub XBAR=0 (exact predictions) and FIFO=real XBAR=1 (real time
                           # FIFO, async clocks, real crossbar)
make VARIANT=orig          # one variant: orig | framing | time | counters | wt (default)
make FIFO=stub             # time FIFO: real (default) | stub, see below
make XBAR=0                # tap driven directly instead of through the crossbar (default XBAR=1)
make TESTCASE=sc03_three_b2b WAVES=1      # one test, with a .ghw waveform in results/
make RANDOM_SEEDS="1 2" RANDOM_ITERS=300  # shorter random traffic (default 8 seeds x 1500 iterations)
make ECA_FIX=addr6         # with a locally patched eca_wb_event, see below
```

`prep_variant.sh` takes the variant sources from the commit that introduced each fix (or from the working
tree for `wt`) into `build/<variant>/src`. The working tree is not changed.

## Time FIFO modes

- **`FIFO=stub`:** `hdl/fifo_stub.vhd` replaces `generic_async_fifo` with a pass-through, and the time is
  a constant. Every prediction is exact.
- **`FIFO=real`:** the real inferred `generic_async_fifo` from general-cores, a running time (+8 ns per
  `clk_ref`, as from `eca_wr_time`) and asynchronous clocks. In monster, `clk_sys` comes from the local
  125 MHz oscillator and `clk_ref` from the WR-disciplined one, so the testbench runs `clk_ref` at
  `REF_PERIOD_PS=7999` and its phase drifts through all values.
- **Tolerance:** the tap's time sample lags the bus by a clock-domain-crossing delay. The model therefore
  predicts each difference as an interval, using `TIME_WINDOW` (default -96..-24 ns).
- **Calibration:** `cal_time_window` measures the lag over `REF_PERIOD_PS` 7950..8050:
  - **`orig` and `framing`:** -88..-32 ns. The tap pushes a sample every 2nd `clk_ref` and pops at most one per
    `clk_sys`. With `clk_ref` slightly fast the 8-entry FIFO fills and the sample ages to -88 ns; with
    `clk_ref` slightly slow it stays at -48..-32 ns. Which case applies depends on the board's oscillator
    offset.
  - **`time`:** -64..-32 ns in both drift directions (window -72..-24 ns). It pushes every 3rd `clk_ref`, so
    the reader always keeps up, and it uses the FIFO head or, when empty, the last popped time. With
    show-ahead the FIFO output is not valid while empty.
  - **Rejected:** limiting the push rate by the FIFO's almost-full flag made it worse (down to -144 ns),
    because the flag reaches the write side only after the read pointer's synchroniser.

## Crossbar (`XBAR=1`)

Two event masters reach the tap through the real `xwb_sdb_crossbar`, set up like `top_bar` in monster
(`g_registered => true`, ECA event input at `0x7FFFFFF0`). The model frames each master's cycles
separately. A `CycleCounter` on the slave side checks that every master cycle reaches the tap as a cycle
of its own, which means CYC drops between masters.

## What is checked

`eca_tap_env.py` holds the environment:

- **EventMaster:** a WB master on the event bus with gap, cycle-split, read-insert and abort knobs. It
  pairs every write with the ECA's ACK or ERR.
- **FramingModel:** the scoreboard. It applies the ECA input framing (writes counted modulo 8 from the
  start of a cycle, a low CYC discards a partial message) to what the bus accepted, and uses ERR to know
  which messages the ECA refused. It never looks at the tap.
- **Checks:** the model predicts every tap register (64-bit cnt_msg, acc, min and max, plus cnt_late,
  cnt_drop and cnt_partial) and the exact list of messages the ECA has to emit. Both are compared after
  every scenario. A partial is a cycle whose accepted writes are not a multiple of 8, counted when CYC
  falls with capture on.

| Test | Content | Variants |
|---|---|---|
| `sc01`..`sc12` | directed framing scenarios from the plain GHDL reference testbenches of the original handover | all; on orig, SC 2, 3, 5-11 are `expect_fail` |
| `sc21_late_offset` | late counter with offset 250 and a negative difference | all |
| `sc22_max_all_late` | max when every message is late. Unpatched flaw: max resets to all ones (-1), not to the most negative value, so it stays -1. Fixed in variant `framing` | all; `expect_fail` on orig |
| `xbar_handover_partial` | master 1 ends with a partial while master 2 already waits for the bus (XBAR=1) | all; `expect_fail` on orig |
| `xbar_b2b_both` | both masters send full messages back to back at 1 word/clk (XBAR=1) | all |
| `random2_seedN` | random traffic from both masters at once (XBAR=1) | all; `expect_fail` on orig |
| `cal_time_window` | lag between the tap's time sample and bus acceptance stays inside `TIME_WINDOW` | all |
| `sc13`..`sc19` | ECA overflow and the drop counter | drop |
| `sc23`..`sc25` | partial counter: partials of 1..7 words, after messages in the same cycle, reads only, aborted cycle, capture off, clear b5, reset register, partial in a refused cycle | partial |
| `random_seedN` | random traffic with ECA stall toggling, partials, reads, short and aborted cycles | all; `expect_fail` on orig |
| `eca_overflow_content` | pins the eca_wb_event defect below | all; `expect_fail` unless `ECA_FIX` is set |

## Known eca_wb_event defect

`eca_wb_event` has a 32-word input buffer, which is 4 message slots (`c_addr1_bits = 5`). But
`rw_limit <= rw_sent + 7` lets up to 7 unread messages in. While the ECA output is stalled (by
`eca_search` or the walker), it ACKs messages that overwrite unread ones. Messages are lost or duplicated,
and one has a corrupted event-ID high word. Both values have been there since the first ECA commit
(2013).

- **Effect on the tests:** after a stall, tests compare only the number of ECA output messages. Content
  mismatches are logged as warnings, and `eca_overflow_content` fails as expected.
- **`ECA_FIX=limit3`:** uses `rw_sent + 3`, so 4 messages are accepted while stalled. It cannot be `+4`,
  because `eca_sdp` writes the bus data into the next free slot on every clock.
- **`ECA_FIX=addr6`:** uses `c_addr1_bits = 6`, so 8 slots and 8 messages are accepted while stalled. It
  costs one more 64x32 MLAB.

Both fixes pass all tests with strict content checks. wr-cores itself is not changed.
