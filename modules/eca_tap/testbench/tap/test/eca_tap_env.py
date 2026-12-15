"""Verification environment for eca_tap in front of the real eca_wb_event.

Pieces:
  EventMaster  WB master on the event bus (tap input) with gap / cycle split / read insert / abort knobs.
               It samples ACK/ERR itself, so every write is paired with the ECA's response.
  CtrlMaster   single-access WB master for the tap registers.
  EcaMonitor   records every message eca_wb_event emits (stb and not stall, clk_ref domain).
  FramingModel the scoreboard. Applies the ECA input framing rule (count writes modulo 8 from the start
               of a cycle, low CYC discards a partial) to what the bus actually accepted, and uses the
               ECA's ERR responses to know which messages were refused. From that it predicts every tap
               register and the exact list of messages the ECA must emit. It never looks at the tap.

Written for cocotb 1.9.x (do not use 2.x, see the repository README).
"""

import os
import random
from dataclasses import dataclass, field

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ClockCycles, Timer, with_timeout

# --- register map (modules/eca_tap/eca_tap_regs.h) -------------------------------------------------
RESET_OWR = 0x00
CLEAR_OWR = 0x04
CAPTURE_RW = 0x08
CNT_MSG_GET = (0x0C, 0x10)    # (_GET_1 high word, _GET_0 low word)
DIFF_ACC_GET = (0x14, 0x18)
DIFF_MIN_GET = (0x1C, 0x20)
DIFF_MAX_GET = (0x24, 0x28)
CNT_LATE_GET = 0x2C
OFFSET_LATE_RW = 0x30
CNT_DROP_GET = 0x34           # since variant counters
CNT_PARTIAL_GET = 0x38        # since variant counters

CLR_MIN, CLR_MAX, CLR_MEAN, CLR_LATE, CLR_DROP, CLR_PARTIAL = (1 << i for i in range(6))

SYS_PERIOD_NS = 16            # 62.5 MHz
REF_PERIOD_NS = 8             # 125 MHz
# On hardware (monster, Arria V) clk_sys comes from the local 125 MHz oscillator and clk_ref from the
# WR-disciplined one: nominally 2:1 but asynchronous, the phase drifts through all values. REF_PERIOD_PS
# sets clk_ref's period; 7999 sweeps the phase over 8 ns every 8000 clk_ref cycles (64 us).

MASK64 = (1 << 64) - 1
INT64_MAX = (1 << 63) - 1
INT64_MIN = -(1 << 63)


def s64(v):
    v &= MASK64
    return v - (1 << 64) if v >> 63 else v


# tap source variants, in the order the fixes were added (see prep_variant.sh). "wt" is the working tree
# and is treated as the newest variant.
VARIANTS = ("orig", "framing", "time", "counters")
VARIANT = os.environ.get("VARIANT") or "wt"
assert VARIANT == "wt" or VARIANT in VARIANTS, f"unknown VARIANT {VARIANT}"
LEVEL = len(VARIANTS) - 1 if VARIANT == "wt" else VARIANTS.index(VARIANT)


def since(variant):
    """True if the tap under test contains the fix that variant introduced."""
    return LEVEL >= VARIANTS.index(variant)


IS_ORIG = LEVEL == 0
HAS_DROP = since("counters")
HAS_PARTIAL = since("counters")
# Known defect in eca_wb_event (wr-cores, since 2013): the input buffer has 4 message slots
# (c_addr1_bits = 5) but rw_limit = rw_sent + 7 lets up to 7 unread messages in. While the ECA output
# is stalled, accepted messages overwrite unread ones: messages are lost or duplicated, all ACKed.
# ECA_FIX selects a locally patched copy (Makefile): "limit3" (rw_sent + 3) or "addr6" (c_addr1_bits = 6).
ECA_FIX = os.environ.get("ECA_FIX") or ""
# FIFO=stub: generic_async_fifo replaced by a pass-through, constant time, exact predictions.
# FIFO=real: the real inferred generic_async_fifo and a running time (8 ns per clk_ref). The tap's time
#            sample then lags the bus by a clock-domain-crossing delay, so predictions become intervals.
FIFO = os.environ.get("FIFO") or "real"
# XBAR=1: two event masters on the real xwb_sdb_crossbar (registered, as top_bar) in front of the tap
XBAR = (os.environ.get("XBAR") or "0") == "1"
REF_PHASE_NS = int(os.environ.get("REF_PHASE_NS") or 0)   # 0..7, start phase of clk_ref
REF_PERIOD_PS = int(os.environ.get("REF_PERIOD_PS") or (7999 if FIFO == "real" else 8000))
# t_tap - t_acc in ns, see FramingModel. Measured by test cal_time_window, override with TIME_WINDOW=lo,hi
# Measured with the real FIFO and asynchronous clocks (REF_PERIOD_PS 7950..8050): -88..-32 ns. The tap
# pushes a time sample every 2nd clk_ref and pops at most one per clk_sys, so with clk_ref slightly fast the
# 8-entry FIFO fills and the sample ages to -88 ns; with clk_ref slightly slow it stays at -48..-32 ns.
# One 8 ns step of margin on each side.
# Through the registered crossbar (XBAR=1) the measured range is the same.
_TW_DEFAULT = {"stub": (0, 0), "real": (-96, -24)}[FIFO]
if since("time") and FIFO == "real":
    # variant time: push every 3rd clk_ref, use the FIFO head or the last popped time.
    # Measured -64..-32 ns over REF_PERIOD_PS 7950..8050, independent of the drift direction.
    _TW_DEFAULT = (-72, -24)
TIME_WINDOW = tuple(int(x) for x in os.environ["TIME_WINDOW"].split(",")) if os.environ.get("TIME_WINDOW") \
    else _TW_DEFAULT


# --- stimulus helpers ------------------------------------------------------------------------------
def msg_words(deadline, tag=0):
    """8 words: id_hi id_lo param_hi param_lo reserved tef dl_hi dl_lo.
    The first six hold recognisable junk (as in the GHDL reference), so misframing shows up as huge diffs.
    tag makes every message unique so the ECA output can be matched in order."""
    junk = [(0xDE000000 // 2 + i * 0x1111 + (tag << 20)) & 0xFFFFFFFF for i in range(6)]
    junk[5] = tag & 0xFFFFFFFF   # tef carries the tag, keeps the hi words of event/param stable
    return junk + [(deadline >> 32) & 0xFFFFFFFF, deadline & 0xFFFFFFFF]


@dataclass
class Message:
    words: list
    captured: bool              # capture was on when its 8th word was accepted
    t_acc: int = 0              # reference time (ns) when its 8th word was accepted
    errs: list = field(default_factory=list)

    @property
    def dropped(self):
        return any(self.errs)

    @property
    def deadline(self):
        return (self.words[6] << 32) | self.words[7]

    def as_eca(self):
        w = self.words
        return ((w[0] << 32) | w[1], (w[2] << 32) | w[3], w[5], (w[6] << 32) | w[7])


class FramingModel:
    """Predicts the tap registers as closed intervals [lo, hi].

    The tap computes deadline - t_tap, where t_tap is the reference time after the time FIFO's clock
    domain crossing. The model knows t_acc, the reference time when the 8th word was accepted, and assumes
    t_tap - t_acc lies in time_window = (lo_ns, hi_ns). With the FIFO stub and constant time the window
    is (0, 0) and every prediction is exact."""

    def __init__(self, time_now, time_window=(0, 0)):
        self.time_now = time_now    # callable: reference time now (ns)
        self.time_window = time_window
        self.capture = False
        self.offset_late = 0
        self.messages = []          # every complete message, in bus order
        self._cycle_words = {}      # per master: accepted writes in its current cycle
        self._cur = {}              # per master: message being assembled
        self.reset_stats()

    # bus events, called by EventMaster -------------------------------------------------------------
    def cycle_end(self, src=0):
        # CYC fell inside a message: the ECA discards it, the tap counts it as partial (if capturing)
        if self._cycle_words.get(src, 0) % 8 and self.capture:
            self.partial += 1
        self._cycle_words[src] = 0
        self._cur[src] = None       # a partial message is discarded

    def write_accepted(self, word, src=0):
        """Framing per master: the crossbar keeps a master's cycle in one piece and drops CYC between
        masters, so each master's cycles are framed on their own. Returns the Message the word belongs to."""
        n = self._cycle_words.get(src, 0)
        if n % 8 == 0:
            self._cur[src] = Message(words=[], captured=False)
        m = self._cur[src]
        m.words.append(word)
        self._cycle_words[src] = n + 1
        if len(m.words) == 8:
            m.captured = self.capture
            m.t_acc = self.time_now()
            self.messages.append(m)
            self._cur[src] = None
        return m

    def diff_range(self, m):
        lo_ns, hi_ns = self.time_window
        return s64(m.deadline - m.t_acc - hi_ns), s64(m.deadline - m.t_acc - lo_ns)

    def late_threshold(self):
        # tap: late if diff < 0, or diff fits 32 bit and its low word < offset. offset is unsigned 32 bit,
        # so this is diff < max(0, offset)
        return max(0, self.offset_late)

    def message_done(self, m):
        """All 8 responses of m are known: update the predicted statistics."""
        if not m.captured:
            return
        dlo, dhi = self.diff_range(m)
        th = self.late_threshold()
        self.cnt += 1
        self.acc = (s64(self.acc[0] + dlo), s64(self.acc[1] + dhi))
        self.min = (min(self.min[0], dlo), min(self.min[1], dhi))
        self.max = (max(self.max[0], dlo), max(self.max[1], dhi))
        self.late = (self.late[0] + (dhi < th), self.late[1] + (dlo < th))
        if m.dropped:
            self.drop += 1

    # register side effects, called by the test -------------------------------------------------------
    MIN_RESET = (INT64_MAX, INT64_MAX)    # tap reset value of min: max positive
    # tap reset value of max: unpatched all ones = -1 (flaw, see test sc22), fixed in variant framing
    MAX_RESET = (-1, -1) if IS_ORIG else (INT64_MIN, INT64_MIN)

    def reset_stats(self):
        self.cnt = self.drop = self.partial = 0
        self.acc, self.late = (0, 0), (0, 0)
        self.min, self.max = self.MIN_RESET, self.MAX_RESET

    def clear(self, flags):
        if flags & CLR_MIN:
            self.min = self.MIN_RESET
        if flags & CLR_MAX:
            self.max = self.MAX_RESET
        if flags & CLR_MEAN:
            self.cnt, self.acc = 0, (0, 0)
        if flags & CLR_LATE:
            self.late = (0, 0)
        if flags & CLR_DROP:
            self.drop = 0
        if flags & CLR_PARTIAL:
            self.partial = 0

    # expectations ------------------------------------------------------------------------------------
    def expected(self):
        """register name -> (lo, hi)"""
        e = {"cnt": (self.cnt, self.cnt), "acc": self.acc, "min": self.min, "max": self.max,
             "late": self.late}
        if HAS_DROP:
            e["drop"] = (self.drop, self.drop)
        if HAS_PARTIAL:
            e["partial"] = (self.partial, self.partial)
        return e

    def expected_eca(self):
        return [m.as_eca() for m in self.messages if not m.dropped]


class EventMaster:
    """Pipelined WB master on the event bus. Every call returns right after a rising edge of clk_sys,
    so signal changes take effect for the next edge, as in the VHDL reference testbench."""

    def __init__(self, dut, model, prefix="ev", src=0):
        self.dut, self.model, self.src = dut, model, src
        self.clk = dut.clk_sys_i
        sig = lambda n: getattr(dut, f"{prefix}_{n}")
        self.cyc, self.stb, self.we, self.dat = sig("cyc_i"), sig("stb_i"), sig("we_i"), sig("dat_i")
        self.ack, self.err, self.stall = sig("ack_o"), sig("err_o"), sig("stall_o")
        self.cycles = 0              # cycles opened by this master
        self._cyc = False
        self._stb = False
        self._accepted = False
        self._pending = []           # accepted ops awaiting ACK/ERR: (kind, Message|None, pos)
        self.sent_complete = 0       # complete messages put on the bus
        self.idle()

    def idle(self):
        self.cyc.value = 0
        self.stb.value = 0
        self.we.value = 0
        self.dat.value = 0

    async def tick(self, n=1):
        for _ in range(n):
            await RisingEdge(self.clk)
            # values read right after the edge are the ones the DUT just sampled
            ack, err = int(self.ack.value), int(self.err.value)
            if ack or err:
                assert self._pending, "event bus: response without an outstanding request"
                kind, m, pos = self._pending.pop(0)
                if kind == "w":
                    m.errs.append(bool(err))
                    if pos == 7:
                        self.model.message_done(m)
            # the request presented before this edge is taken if STALL was low
            self._accepted = self._stb and not int(self.stall.value)
            if self._accepted:
                self._stb = False

    async def _issue(self, we, dat):
        if not self._cyc:
            self._cyc = True
            self.cycles += 1
        self.cyc.value = 1
        self.stb.value = 1
        self.we.value = we
        self.dat.value = dat
        self._stb = True
        while True:
            await self.tick()
            if self._accepted:
                break

    async def write(self, word, gap=1):
        await self._issue(1, word)
        m = self.model.write_accepted(word, self.src)
        pos = len(m.words) - 1
        if pos == 7:
            self.sent_complete += 1
        self._pending.append(("w", m, pos))
        self.stb.value = 0
        if gap > 0:
            await self.tick(gap)

    async def read(self, gap=1):
        await self._issue(0, 0xBAD0BAD0)
        self._pending.append(("r", None, None))
        self.stb.value = 0
        self.we.value = 1
        await self.tick(gap + 1)

    async def words(self, words, gap=1):
        for w in words:
            await self.write(w, gap)

    async def end_cycle(self, idle=3, abort=False):
        """Drop CYC. Unless abort, wait for all outstanding responses first (proper WB master).
        The ECA still answers an aborted write one clock later, tick() pairs that up as well.
        CYC stays low for at least one clock edge (idle >= 1), otherwise the next cycle would simply
        continue this one."""
        idle = max(1, idle)
        self.stb.value = 0
        if not abort:
            for _ in range(8):
                if not self._pending:
                    break
                await self.tick()
            assert not self._pending, "event bus: missing ACK/ERR"
        self.cyc.value = 0
        self._cyc = False
        self.model.cycle_end(self.src)
        await self.tick(idle)

    async def flush(self):
        """Collect responses that are still in flight after an aborted cycle."""
        for _ in range(4):
            if not self._pending:
                return
            await self.tick()
        assert not self._pending, "event bus: missing ACK/ERR after abort"


class CtrlMaster:
    """Single-access WB master. prefix selects the port group, e.g. "ctrl" -> ctrl_cyc_i, ctrl_ack_o.
    base is added to every address (e.g. a device behind a crossbar)."""

    def __init__(self, dut, timeout_clks=200, prefix="ctrl", base=0):
        self.dut = dut
        self.base = base
        self.clk = dut.clk_sys_i
        self.timeout_clks = timeout_clks
        sig = lambda n: getattr(dut, f"{prefix}_{n}")
        self.cyc, self.stb, self.we, self.adr, self.dat_i = (sig("cyc_i"), sig("stb_i"), sig("we_i"),
                                                             sig("adr_i"), sig("dat_i"))
        self.dat_o, self.ack, self.err, self.stall = sig("dat_o"), sig("ack_o"), sig("err_o"), sig("stall_o")
        for h in (self.cyc, self.stb, self.we, self.adr, self.dat_i):
            h.value = 0

    async def _access(self, adr, we, dat=0):
        self.cyc.value = 1
        self.stb.value = 1
        self.we.value = we
        self.adr.value = self.base + adr
        self.dat_i.value = dat
        # an unbound or missing wb_skidpad never acks: fail instead of hanging
        for _ in range(self.timeout_clks):
            await RisingEdge(self.clk)
            if not int(self.stall.value):
                break
        else:
            raise AssertionError(f"ctrl 0x{adr:02x}: stalled forever")
        self.stb.value = 0
        for _ in range(self.timeout_clks):
            await RisingEdge(self.clk)
            ack, err = int(self.ack.value), int(self.err.value)
            if ack or err:
                break
        else:
            raise AssertionError(f"ctrl 0x{adr:02x}: no ACK/ERR")
        val = int(self.dat_o.value) if not we else None   # write-only registers return X here
        self.cyc.value = 0
        await RisingEdge(self.clk)
        if err:
            raise AssertionError(f"ctrl 0x{adr:02x}: ERR")
        return val

    async def write(self, adr, dat):
        await self._access(adr, 1, dat)

    async def read(self, adr):
        return await self._access(adr, 0)

    async def read64(self, pair):
        hi = await self.read(pair[0])
        lo = await self.read(pair[1])
        return s64((hi << 32) | lo)


class PassiveBusMonitor:
    """Watches a WB bus it does not drive (prefix_cyc_o, _stb_o, _we_o, _dat_o, _ack_o, _err_o, _stall_o) and
    feeds the FramingModel exactly like EventMaster does: accepted writes, their ACK/ERR, cycle ends.
    Use it when the traffic comes from real RTL (e.g. the Etherbone slave)."""

    def __init__(self, dut, model, prefix="bus", src=0):
        self.dut, self.model, self.src = dut, model, src
        sig = lambda n: getattr(dut, f"{prefix}_{n}")
        self.cyc, self.stb, self.we, self.dat = sig("cyc_o"), sig("stb_o"), sig("we_o"), sig("dat_o")
        self.ack, self.err, self.stall = sig("ack_o"), sig("err_o"), sig("stall_o")
        self.cycles = 0
        self.sent_complete = 0
        self.write_times = []          # clk_sys edge index of every accepted write
        self.clk_count = 0
        self._pending = []
        self._task = cocotb.start_soon(self._run())

    async def _run(self):
        last_cyc = 0
        while True:
            await RisingEdge(self.dut.clk_sys_i)
            self.clk_count += 1
            cyc = int(self.cyc.value)
            ack, err = int(self.ack.value), int(self.err.value)
            if ack or err:
                assert self._pending, "bus monitor: response without an outstanding request"
                kind, m, pos = self._pending.pop(0)
                if kind == "w":
                    m.errs.append(bool(err))
                    if pos == 7:
                        self.model.message_done(m)
            if cyc and not last_cyc:
                self.cycles += 1
            if cyc and int(self.stb.value) and not int(self.stall.value):
                if int(self.we.value):
                    m = self.model.write_accepted(int(self.dat.value), self.src)
                    pos = len(m.words) - 1
                    self.sent_complete += pos == 7
                    self._pending.append(("w", m, pos))
                    self.write_times.append(self.clk_count)
                else:
                    self._pending.append(("r", None, None))
            if last_cyc and not cyc:
                self.model.cycle_end(self.src)
            last_cyc = cyc

    async def flush(self, clk=8):
        for _ in range(clk):
            if not self._pending:
                return
            await RisingEdge(self.dut.clk_sys_i)
        assert not self._pending, "bus monitor: missing ACK/ERR"


class EcaMonitor:
    def __init__(self, dut, stall=None):
        self.dut = dut
        self.stall = stall if stall is not None else dut.eca_stall_i   # full-ECA setup: eca_stall_o
        self.msgs = []
        self._task = cocotb.start_soon(self._run())

    async def _run(self):
        d = self.dut
        while True:
            await RisingEdge(d.clk_ref_i)
            if int(d.eca_stb_o.value) and not int(self.stall.value):
                m = tuple(_val(s) for s in (d.eca_event_o, d.eca_param_o, d.eca_tef_o, d.eca_time_o))
                if any(isinstance(x, str) for x in m):
                    d._log.warning(f"ECA output #{len(self.msgs)} has unresolved bits: {m}")
                self.msgs.append(m)


def _fmt(m):
    if m is None:
        return "-"
    return "(" + ", ".join(f"0x{x:x}" if isinstance(x, int) else x for x in m) + ")"


def _val(sig):
    """int if fully resolved, otherwise the raw bit string, so a bad message shows up in the scoreboard
    instead of crashing the monitor"""
    v = sig.value
    return int(v) if v.is_resolvable else v.binstr


class CycleCounter:
    """Counts cycles (CYC rising edges) on the slave side of the event bus, i.e. what the tap sees."""

    def __init__(self, dut):
        self.dut, self.count = dut, 0
        self._task = cocotb.start_soon(self._run())

    async def _run(self):
        last = 0
        while True:
            await RisingEdge(self.dut.clk_sys_i)
            v = int(self.dut.tap_cyc_o.value)
            self.count += v and not last
            last = v


class RandomStall:
    """Toggles the ECA output stall with random hold times (clk_ref cycles), like rnd_stall in tb_drop."""

    def __init__(self, dut, rng, max_hold=1500):
        self.dut, self.rng, self.max_hold = dut, rng, max_hold
        self._task = cocotb.start_soon(self._run())

    async def _run(self):
        while True:
            self.dut.eca_stall_i.value = int(self.rng.random() < 0.5)
            await ClockCycles(self.dut.clk_ref_i, self.rng.randint(1, self.max_hold))

    def stop(self):
        self._task.kill()
        self.dut.eca_stall_i.value = 0


class Env:
    """One per test: clocks, reset, drivers, monitor, model."""

    T0 = 1000

    def __init__(self, dut):
        self.dut = dut
        self.model = FramingModel(self.time_now, TIME_WINDOW)
        self.ev = EventMaster(dut, self.model, "ev", 0)
        self.ev2 = EventMaster(dut, self.model, "ev2", 1) if XBAR else None
        self.masters = [self.ev] + ([self.ev2] if XBAR else [])
        self.ctrl = CtrlMaster(dut)
        self.log = dut._log
        self.stalled_ever = False    # ECA output was stalled at some point in this test
        self.identity_valid = True   # cnt_msg and cnt_drop were only ever cleared together

    async def start(self):
        d = self.dut
        cocotb.start_soon(Clock(d.clk_sys_i, SYS_PERIOD_NS, units="ns").start())
        d.clk_ref_i.value = 0
        if REF_PHASE_NS:            # clk_ref lags clk_sys by this much (fixed but unknown on hardware)
            await Timer(REF_PHASE_NS, units="ns")
        cocotb.start_soon(Clock(d.clk_ref_i, REF_PERIOD_PS, units="ps").start())
        d.time_ref_i.value = self.T0
        d.eca_stall_i.value = 0
        d.rst_n_i.value = 0
        await ClockCycles(d.clk_sys_i, 5)
        d.rst_n_i.value = 1
        await ClockCycles(d.clk_sys_i, 5)
        self.eca = EcaMonitor(d)
        self.tap_cycles = CycleCounter(d)
        await self.set_capture(True)

    def time_now(self):
        """Reference time the tap would sample now, in ns (constant T0 with the FIFO stub)."""
        return int(self.dut.time_o.value)

    def stall(self, on):
        self.dut.eca_stall_i.value = int(on)
        self.stalled_ever |= bool(on)

    def random_stall(self, rng):
        self.stalled_ever = True
        return RandomStall(self.dut, rng)

    # register helpers that keep the model in step -----------------------------------------------------
    async def set_capture(self, on):
        await self.ctrl.write(CAPTURE_RW, int(on))
        self.model.capture = on

    async def clear(self, flags):
        await self.ctrl.write(CLEAR_OWR, flags)
        if bool(flags & CLR_MEAN) != bool(flags & CLR_DROP):
            self.identity_valid = False
        if not HAS_DROP:
            flags &= ~CLR_DROP
        if not HAS_PARTIAL:
            flags &= ~CLR_PARTIAL
        self.model.clear(flags)

    async def sw_reset(self):
        await self.ctrl.write(RESET_OWR, 1)
        self.model.reset_stats()
        self.identity_valid = len(self.eca.msgs) == 0

    async def set_offset_late(self, v):
        await self.ctrl.write(OFFSET_LATE_RW, v)
        self.model.offset_late = v

    # stimulus shorthands (names follow the GHDL reference) -------------------------------------------
    _tag = 0

    def new_msg(self, delta, gap=1):
        """Deadline = now + delta. With running time, add the expected transfer time of the 8 words,
        so delta is roughly the difference the tap will see."""
        Env._tag += 1
        lead = 8 * (gap + 1) * SYS_PERIOD_NS if FIFO == "real" else 0
        return msg_words(self.time_now() + lead + delta, Env._tag)

    async def msg(self, delta, gap=1, master=None):
        await (master or self.ev).words(self.new_msg(delta, gap), gap)

    async def partial(self, n, delta=0, gap=1, master=None):
        await (master or self.ev).words(self.new_msg(delta, gap)[:n], gap)

    async def clean(self):
        for delta in (100, 200, 300):
            await self.msg(delta)
            await self.ev.end_cycle()

    # checking -----------------------------------------------------------------------------------------
    async def read_stats(self):
        r = {}
        r["cnt"] = await self.ctrl.read64(CNT_MSG_GET)
        r["acc"] = await self.ctrl.read64(DIFF_ACC_GET)
        r["min"] = await self.ctrl.read64(DIFF_MIN_GET)
        r["max"] = await self.ctrl.read64(DIFF_MAX_GET)
        r["late"] = await self.ctrl.read(CNT_LATE_GET)
        if HAS_DROP:
            r["drop"] = await self.ctrl.read(CNT_DROP_GET)
        if HAS_PARTIAL:
            r["partial"] = await self.ctrl.read(CNT_PARTIAL_GET)
        return r

    async def check(self, name, drain=True, content=None):
        """Compare tap registers and ECA output against the model. Raises AssertionError on mismatch.
        content: True = ECA output must match the model message by message. None (default) = True unless
        the ECA output was stalled in this test and the eca_wb_event overflow defect is not fixed (ECA_FIX);
        then a mismatch is only logged and just the number of ECA output messages is checked."""
        for mst in self.masters:
            await mst.flush()
        if drain:                    # let the ECA emit everything it accepted, then compare its output
            self.dut.eca_stall_i.value = 0
            await ClockCycles(self.dut.clk_sys_i, 800)
        else:
            await ClockCycles(self.dut.clk_sys_i, 40)
        got = await self.read_stats()
        m = self.model
        exp = m.expected()
        eca_exp = m.expected_eca()
        fmt = {k: (lo if lo == hi else f"{lo}..{hi}") for k, (lo, hi) in exp.items()}
        self.log.info(f"[{VARIANT}/{FIFO}] {name}: tap {got} | model {fmt} | "
                      f"eca out {len(self.eca.msgs)} exp {len(eca_exp)} | sent {sum(x.sent_complete for x in self.masters)}")
        errors = [f"{k}: tap {got[k]} not in model {fmt[k]}" for k, (lo, hi) in exp.items()
                  if not lo <= got[k] <= hi]
        # every master cycle must reach the tap as a cycle of its own (CYC drops between masters)
        master_cycles = sum(mst.cycles for mst in self.masters)
        if self.tap_cycles.count != master_cycles:
            errors.append(f"tap saw {self.tap_cycles.count} cycles, masters opened {master_cycles}")
        if content is None:
            content = bool(ECA_FIX) or not self.stalled_ever
        if drain and len(self.eca.msgs) != len(eca_exp):
            errors.append(f"ECA output has {len(self.eca.msgs)} messages, model expects {len(eca_exp)}")
        if drain and self.eca.msgs != eca_exp:
            sent_tefs = [x.words[5] for x in m.messages]
            for i in range(max(len(self.eca.msgs), len(eca_exp))):
                g = self.eca.msgs[i] if i < len(self.eca.msgs) else None
                e = eca_exp[i] if i < len(eca_exp) else None
                if g != e:
                    self.log.warning(f"ECA output #{i}: got {_fmt(g)} expected {_fmt(e)}")
            self.log.warning(f"tef tags of all complete messages in bus order: {sent_tefs}, "
                             f"dropped: {[x.words[5] for x in m.messages if x.dropped]}")
            bad = sum(g != e for g, e in zip(self.eca.msgs, eca_exp))
            if content:
                errors.append(f"ECA output content differs from model in {bad} messages")
            else:
                self.log.warning(f"{name}: {bad} ECA output messages differ in content: known eca_wb_event "
                                 "overflow defect, not checked (set ECA_FIX to check)")
        if HAS_DROP and drain:
            # the register-only identity from the handover: accepted by the ECA = cnt_msg - cnt_drop
            all_captured = all(x.captured for x in m.messages)
            if all_captured and self.identity_valid and got["cnt"] - got["drop"] != len(self.eca.msgs):
                errors.append(f"cnt_msg - cnt_drop = {got['cnt'] - got['drop']} != ECA output {len(self.eca.msgs)}")
        assert not errors, f"{name}: " + "; ".join(errors)


def rng_for(seed):
    return random.Random(seed)


async def guarded(coro, us=20000):
    """Every test body runs under a timeout so a hang is a failure, not a stuck run."""
    return await with_timeout(coro, us, "us")
