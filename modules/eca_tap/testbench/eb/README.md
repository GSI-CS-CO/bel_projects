# Etherbone into the ECA, with the tap

The Etherbone path into the ECA, as in monster, with real Etherbone/UDP frames:

```
Ethernet frames (Python) -> eb_ethernet_slave -> xwb_sdb_crossbar (registered, like top_bar)
  -> eca_tap (variant) -> eca_wb_event -> wr_eca
```

- **Frames** (`test/eb_frames.py`): byte-exact Ethernet II + IPv4 (header checksum) + UDP to port `0xEBD0` +
  Etherbone header and records, padded to 60 bytes. They go onto the 16-bit WR fabric with a leading class-7
  status word, as the WR endpoint delivers them, and an inter-frame gap of 10 words. Records write with
  `wr_fifo` to `0x7FFFFFF0`; `drop_cyc` decides where CYC falls.
- **Checks:** a `PassiveBusMonitor` (`../tap/test/eca_tap_env.py`) watches the bus at the tap input and
  feeds the same `FramingModel` as the eca_tap tests. Every test then compares:
  - the tap registers (cnt_msg; acc/min/max within the time window; cnt_late; cnt_drop; cnt_partial) with the model;
  - every message the ECA input took with the messages the bus ACKed;
  - `cnt_msg - cnt_drop` with the number of messages the ECA took.
- **Tap time:** the tap gets the ECA's own time (`a_time_o`), as in monster. Clocks are asynchronous
  (`REF_PERIOD_PS=7999`).
- **Simulation-only RAM model:** the Etherbone FIFOs use `generic_simple_dpram` from the general-cores
  xilinx directory, which is inferred VHDL and functionally the same. The altera version needs `altsyncram`.

```
cd modules/eca_tap/testbench/eb/test
make                       # VARIANT=wt (working tree)
make all-variants          # orig, framing, time, counters
make HWINIT=1 TESTCASE=eb_overload   # K matching rules, frames of 20/40/60 messages
make tools-test            # eb_tools, see below
```

- **`HWINIT=1`:** when the `eca_wb_event` buffer overflows, `eca_sdp` reads a word that is written in the same
  clock. Plain simulation turns that into `X`, which then stops the simulation inside the ECA. `hwinit.py`
  makes local copies of `eca_sdp` and `eca_search` in which RAM and registers start at 0, as on Altera, and
  such a read returns the old data. wr-cores is not changed.
- **ECA programming:** `eca_ctl.py` (register map, Python port of saftlib's `ECA::compile()`) programs the
  rules for `eb_overload`.

| Test | Content | orig |
|---|---|---|
| `eb_single` | one frame, one message | pass |
| `eb_dm_one_record` | 20 messages in one record (one cycle); measures the bus word rate | pass |
| `eb_dm_records` | 20 records with `drop_cyc` (one cycle per message) | pass |
| `eb_dm_no_drop` | 20 records without `drop_cyc` (one cycle per frame) | pass |
| `eb_back_to_back` | 5 frames x 20 messages | pass |
| `eb_partial_in_cycle` | a 5-word partial and a full message in one cycle, then clean frames | `expect_fail` |
| `eb_truncated` | a frame cut in the middle of a message, then clean frames | `expect_fail` |
| `eb_overload` | K rules matching every message (needs `HWINIT=1`), measurement | - |
| `eb_tools` | the real Etherbone tools over tap0 (`make tools-test`) | `expect_fail` |

## Real Etherbone tools over tap0

`eb_tools` opens the existing `tap0` (container side 192.0.2.1, set up once per session by `tap-setup.sh`)
and bridges it to the WR fabric: Ethernet frames for the slave's MAC go in unchanged, reply frames go back.
The Etherbone slave takes the DUT address 192.0.2.2 / `02:00:00:00:00:02`, which has a static ARP entry. No
extra privileges are needed. The tap's control registers sit on the crossbar at 0x1000 with their SDB
record, so the tools find the devices as on hardware:

```
cd modules/eca_tap/testbench/eb/test
make tools-test            # builds the tools, then runs eb_tools on the working tree
make tools-test VARIANT=orig
```

- **Tools:** `../tools/build_tools.sh` builds the `eb-mon` of this checkout (`tools/`) and `../tools/eb-inject`
  against an installed libetherbone (`/opt/etherbone`, `/usr/local` or `EB_PREFIX`), or builds libetherbone
  from etherbone-core if there is none (needs autotools). `eb-inject` writes correct, partial (`-w`),
  single-word, multi-message (`-m one`) and mixed (`-p 5,8`: partial and full in one cycle) traffic to the
  ECA input; it is meant for the hardware tests as
  well.
- **Test sequence:** `eb-ls`, then `eb-inject` (3 messages; 2 in one cycle; a 5-word partial; 8 single-word
  cycles), `eb-write` of one word, 2 clean messages, a 5-word partial and a full message in one cycle
  (`eb-inject -p 5,8`: the ECA input and the tap take one mixed message and discard the last 5 words), and
  finally `eb-mon -k`. The tap is checked against
  the model, and `eb-mon`'s message and partial counts must match the registers.
- **Results (2026-11-12):**
  - **Patched variants:** `eb-ls` finds `ECA_UNIT:EVENTS_IN` and `ECA-Tap`. `eb-mon -k` reports 7 messages
    and `# of dropped msgs : 0`; the partial and the single-word cycles are ignored.
  - **Unpatched tap:** `eb-mon` reports 8 messages (the 8 single-word cycles counted as one, flaw #7) and a
    garbage max (misframing after the partial).
- **Tool bug found:** against the unpatched tap, the patched `eb-mon` prints a drop count instead of `n/a`.
  The unpatched register block answers the unmapped register 0x34 with ACK and undefined data, not ERR, so
  `wb_eca_stats_get_dropped()` cannot detect old gateware by a read error. Fixed (2026-11-16, commit
  "eb-mon: detect old ECA tap gateware by SDB ABI minor"): the function requires SDB ABI minor >= 1 (raised
  together with cnt_drop). Re-run: `orig` prints `n/a (not in gateware)`, the patched tap prints `0`; both PASS.

## Findings

- **Word rate:** within a record, the Etherbone slave writes one word every 2.0 clk_sys (1 Gbit/s fabric,
  16 bit wide). With a record per message it is 2.6, and over back-to-back frames 2.2. Real Etherbone
  traffic therefore arrives at 1/2 word/clk or slower.
- **Partial inside a cycle:** when a record leaves a partial message inside a cycle, the next record's words
  complete it. The ECA itself then executes a mixed message, built from the partial and the start of the
  next one. That is how the ECA input frames messages, not a tap effect. The patched tap frames it the same
  way, and the unpatched tap stays shifted afterwards.
- **Overload over real Etherbone** (`eb_overload`, `HWINIT=1`, time variant; K rules matching every message,
  20 messages per record, frames back to back with a 10-word gap; `NxF` = F frames of N messages):

  | K | 20 | 40 | 45 (max per frame) | 20x8 | 40x4 |
  |---|---|---|---|---|---|
  | 24-32 | 0 | 0 | 0 | 0 | 0 |
  | 36 | – | – | 0 | 0 | 12 corrupted |
  | 40 | 0 | 4 corrupted | 6 corrupted | 59 corrupted, 2 refused | 41 corrupted, 15 refused |
  | 48 | 0 | 9 corrupted, 9 refused | | | |
  | 64 | 5 corrupted | 7 corrupted, 18 refused | | | |

  A frame holds at most 45 messages with 20 per record (1500-byte MTU); bigger frames are dropped by the
  Etherbone slave. Sustained traffic over several frames still reaches the threshold. Corruption over
  Etherbone starts at about 36 actions per event, and a single full frame is enough from about 40.
- **Truncated frame:** the Etherbone slave ends the cycle at the end of the frame, and the partial message is
  discarded. That matches the patched tap; the unpatched tap stays shifted.

## Hardware: first test over USB (pexarria5/control)

`hw/usb_partial.sh [device]` runs the `eb_tools` traffic against a real board, with the tools from
`make tools` (`test/build/tools/bin`, or `EB_TOOLS=<dir>`). Deadlines come from the board time (`eb-mon -v`, Current TAI;
`eb-mon -d` is broken upstream: listed in help and getopt, but no `case 'd'`).

Result 2026-11-16, gateware with the fixes up to the eb-mon detection commit (log not kept in the repository):

- **Part A (framing):** 7 messages, as in the sim; partial, single-word cycles and the eb-write word ignored.
  dl - ts +0.894..+0.962 s for deadline now + 1 s (USB latency between time read and injection), 0 late,
  dropped 0.
- **Part B (only late messages):** 3 messages, 3 late, max -1.0383 s (not -1: max reset fix confirmed).
  Directly after `ecatapreset`, min/max read INT64_MAX/INT64_MIN.
- **eb-mon display bug (upstream):** `ave` and `calc latency` cast to int32 and overflow for |ave| > 2.1 s.
- Not testable over USB: drops (USB is far too slow to fill the ECA input).

Old (unpatched) image, same script, 2026-11-16:

- **Part A:** 8 messages (single-word cycles counted as one), max 0x12345665c139e090 = event ID
  0x12345678_0000000x minus board time (~78 s): after the partial the tap takes event-ID words as the
  deadline. `# of dropped msgs : n/a (not in gateware)`, so the eb-mon detection fix works on real
  old gateware.
- **Part B:** still misframed (`ecatapreset` does not realign the old tap), min/max again event ID - time,
  0 late. The max = -1 flaw is therefore not reached here; it needs part B alone on a freshly
  power-cycled board.
