"""Goal 3: Etherbone/UDP frames through the real eb_ethernet_slave, crossbar, eca_tap, eca_wb_event and wr_eca.

The bus at the tap input is watched by a PassiveBusMonitor that feeds the same FramingModel as the eca_tap
tests, so every check is independent of how the Etherbone core shapes the traffic:
  - tap registers (cnt_msg, acc/min/max within the time window, cnt_late, cnt_drop) against the model
  - every message the ECA input takes against the messages the bus ACKed
VARIANT selects the tap sources (orig | framing | time | counters | wt), as in ../../tap.
"""

import json
import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge, Timer, with_timeout

from eca_tap_env import (CtrlMaster, EcaMonitor, FramingModel, PassiveBusMonitor, msg_words, VARIANT, IS_ORIG, HAS_DROP, HAS_PARTIAL,
                         ECA_FIX, TIME_WINDOW, SYS_PERIOD_NS, REF_PERIOD_PS, CAPTURE_RW, CNT_MSG_GET,
                         DIFF_ACC_GET, DIFF_MIN_GET, DIFF_MAX_GET, CNT_LATE_GET, CNT_DROP_GET, CNT_PARTIAL_GET)
from eca_ctl import Eca, MASK64
from eb_frames import eb_frame, eb_record, FabricSource

HWINIT = bool(os.environ.get("HWINIT"))
TAP = bool(os.environ.get("TAP"))          # run the Etherbone tools over the TAP interface (eb_tools test)
TAP_IF = os.environ.get("TAP_IF") or "tap0"
TOOLS = os.environ.get("EB_TOOLS") or os.path.abspath("build/tools/bin")
# The Etherbone slave takes the DUT address of the TAP setup (tap-setup.sh): 192.0.2.2 with the static ARP
# entry for 02:00:00:00:00:02; the container side of tap0 is 192.0.2.1.
EB_MAC, EB_IP = 0x020000000002, 0xC0000202
HOST_MAC = 0x020000000001
RESULTS = "results"


class EbEnv:
    def __init__(self, dut):
        self.dut = dut
        self.log = dut._log
        self.model = FramingModel(self.time_now, TIME_WINDOW)
        self.tap = CtrlMaster(dut, prefix="tap_ctrl", base=0x1000)   # host port -> crossbar -> tap
        self.eb_cfg = CtrlMaster(dut, prefix="eb_cfg")
        self.eca_ctl = Eca(CtrlMaster(dut, timeout_clks=2000, prefix="eca_ctrl"))
        self.fab = FabricSource(dut)
        self.tag = 0

    def time_now(self):
        return int(self.dut.time_o.value)

    async def start(self, conditions=()):
        d = self.dut
        d.rst_n_i.value = 0                     # before any clock edge
        cocotb.start_soon(Clock(d.clk_sys_i, SYS_PERIOD_NS, units="ns").start())
        d.clk_ref_i.value = 0
        await Timer(3, units="ns")
        cocotb.start_soon(Clock(d.clk_ref_i, REF_PERIOD_PS, units="ps").start())   # async, drifting phase
        await ClockCycles(d.clk_sys_i, 20)
        d.rst_n_i.value = 1
        await ClockCycles(d.clk_sys_i, 20)
        # Etherbone slave's own address, used for its replies
        await self.eb_cfg.write(0x10, EB_MAC >> 32)
        await self.eb_cfg.write(0x14, EB_MAC & 0xFFFFFFFF)
        await self.eb_cfg.write(0x18, EB_IP)
        await self.eb_cfg.write(0x1C, 0xEBD0)
        info = await self.eca_ctl.info()
        self.search_size = info["search_capacity"]
        await self.eca_ctl.program(list(conditions), self.search_size)
        await self.tap.write(CAPTURE_RW, 1)
        self.model.capture = True
        await ClockCycles(d.clk_sys_i, 50)
        self.bus = PassiveBusMonitor(d, self.model, prefix="bus")
        self.eca = EcaMonitor(d, stall=d.eca_stall_o)

    def msgs(self, n, delta=200000, event_id=None):
        """n messages (8 words each), deadline now + delta ns, unique tags."""
        out = []
        for _ in range(n):
            self.tag += 1
            w = msg_words(self.time_now() + delta, self.tag)
            if event_id is not None:
                w[0], w[1] = event_id >> 32, event_id & 0xFFFFFFFF
            out.append(w)
        return out

    async def drained(self, quiet_clks=64, max_clks=50000):
        quiet = 0
        for _ in range(max_clks):
            await RisingEdge(self.dut.clk_ref_i)
            busy = int(self.dut.eca_stb_o.value) or int(self.dut.eca_stall_o.value) or int(self.dut.bus_cyc_o.value)
            quiet = 0 if busy else quiet + 1
            if quiet > quiet_clks:
                return
        raise AssertionError("never became idle")

    async def read_stats(self):
        t = self.tap

        async def r64(pair):
            hi, lo = await t.read(pair[0]), await t.read(pair[1])
            v = (hi << 32) | lo
            return v - (1 << 64) if v >> 63 else v
        r = {"cnt": await r64(CNT_MSG_GET), "acc": await r64(DIFF_ACC_GET), "min": await r64(DIFF_MIN_GET),
             "max": await r64(DIFF_MAX_GET), "late": await t.read(CNT_LATE_GET)}
        if HAS_DROP:
            r["drop"] = await t.read(CNT_DROP_GET)
        if HAS_PARTIAL:
            r["partial"] = await t.read(CNT_PARTIAL_GET)
        return r

    async def check(self, name, content=True):
        await self.bus.flush()
        await self.drained()
        await ClockCycles(self.dut.clk_sys_i, 40)
        got = await self.read_stats()
        exp = self.model.expected()
        eca_exp = self.model.expected_eca()
        fmt = {k: (lo if lo == hi else f"{lo}..{hi}") for k, (lo, hi) in exp.items()}
        self.log.info(f"[{VARIANT}] {name}: tap {got} | model {fmt} | eca in {len(self.eca.msgs)} exp "
                      f"{len(eca_exp)} | bus cycles {self.bus.cycles}, complete msgs {self.bus.sent_complete}")
        errors = [f"{k}: tap {got[k]} not in model {fmt[k]}" for k, (lo, hi) in exp.items()
                  if not lo <= got[k] <= hi]
        if len(self.eca.msgs) != len(eca_exp):
            errors.append(f"ECA input took {len(self.eca.msgs)} messages, model expects {len(eca_exp)}")
        bad = sum(g != e for g, e in zip(self.eca.msgs, eca_exp))
        if bad:
            (errors.append if content else lambda x: self.log.warning(x + " (not checked)"))(
                f"{bad} ECA input messages differ in content")
        if HAS_DROP and got["cnt"] - got["drop"] != len(self.eca.msgs):
            errors.append(f"cnt_msg - cnt_drop = {got['cnt'] - got['drop']} != ECA input {len(self.eca.msgs)}")
        assert not errors, f"{name}: " + "; ".join(errors)
        return got

    def word_rate(self, first=0):
        """clk_sys per accepted write on the bus at the tap input, over consecutive writes."""
        t = self.bus.write_times[first:]
        gaps = [b - a for a, b in zip(t, t[1:]) if b - a < 64]
        return (sum(gaps) / len(gaps)) if gaps else None


def eb_test(xfail_orig=False, timeout_us=100000, skip=False):
    def deco(fn):
        async def run(dut):
            env = EbEnv(dut)

            async def body():
                await fn(env)
            await with_timeout(body(), timeout_us, "us")
        name = fn.__name__.replace("_impl", "")
        run.__name__ = run.__qualname__ = name
        run.__doc__ = fn.__doc__
        # cocotb looks tests up by module attribute name; the def statement keeps the _impl name
        globals()[name] = cocotb.test(expect_fail=xfail_orig and IS_ORIG, skip=skip)(run)
        return fn
    return deco


# --- tests ----------------------------------------------------------------------------------------------

@eb_test()
async def eb_single_impl(env):
    """One frame, one message, one record with drop_cyc."""
    await env.start()
    await env.fab.send(eb_frame([eb_record(env.msgs(1)[0])]))
    await env.check("single message")


@eb_test()
async def eb_dm_one_record_impl(env):
    """Data-Master-like frame: 20 messages in one record (160 words, wr_fifo), CYC drops after it.
    Also measures the word rate the Etherbone slave achieves on the bus."""
    await env.start()
    words = [w for m in env.msgs(20) for w in m]
    await env.fab.send(eb_frame([eb_record(words)]))
    rate = env.word_rate()
    env.log.info(f"bus word rate: one write every {rate:.2f} clk_sys")
    got = await env.check("20 messages, one record")
    save("dm_one_record", {"clk_per_word": rate, "tap": got})


@eb_test()
async def eb_dm_records_impl(env):
    """20 records of one message each, every record with drop_cyc: one cycle per message."""
    await env.start()
    await env.fab.send(eb_frame([eb_record(m) for m in env.msgs(20)]))
    env.log.info(f"bus word rate: one write every {env.word_rate():.2f} clk_sys")
    await env.check("20 records with drop_cyc")


@eb_test()
async def eb_dm_no_drop_impl(env):
    """20 records of one message each without drop_cyc: the whole frame is one cycle; the Etherbone slave
    drops CYC at the end of the frame."""
    await env.start()
    ms = env.msgs(20)
    await env.fab.send(eb_frame([eb_record(m, drop_cyc=(i == len(ms) - 1)) for i, m in enumerate(ms)]))
    await env.check("20 records, one cycle")


@eb_test()
async def eb_back_to_back_impl(env):
    """5 frames of 20 messages each, minimal inter-frame gap."""
    await env.start()
    for _ in range(5):
        await env.fab.send(eb_frame([eb_record([w for m in env.msgs(20) for w in m])]), gap=10)
    env.log.info(f"bus word rate: one write every {env.word_rate():.2f} clk_sys")
    await env.check("5 frames x 20 messages")


@eb_test(xfail_orig=True)
async def eb_partial_in_cycle_impl(env):
    """A 5-word partial and a full message in the same cycle (no drop_cyc between): the ECA frames the 13
    words modulo 8 and takes a mixed message; the tap must frame them the same way. Then clean frames:
    the partial at the cycle end must not shift the tap (unpatched tap: flaw #1)."""
    await env.start()
    part, full = env.msgs(1)[0][:5], env.msgs(1)[0]
    await env.fab.send(eb_frame([eb_record(part, drop_cyc=False), eb_record(full)]))
    for _ in range(3):
        await env.fab.send(eb_frame([eb_record(env.msgs(1)[0])]))
    await env.check("partial and message in one cycle, then clean")


@eb_test(xfail_orig=True)
async def eb_truncated_impl(env):
    """A frame cut short in the middle of a message (UDP/IP lengths announce more): the Etherbone slave
    ends the cycle at the frame end, leaving a partial message. Then clean frames."""
    await env.start()
    words = [w for m in env.msgs(3) for w in m]
    # EB header + record header + base address = 3 words, then 8 + 8 + 4 data words
    await env.fab.send(eb_frame([eb_record(words)], truncate_words=3 + 20))
    for _ in range(3):
        await env.fab.send(eb_frame([eb_record(env.msgs(1)[0])]))
    await env.check("truncated frame, then clean")


# --- realistic overload: K rules matching every message, Data-Master-like frames (needs HWINIT) -------------

EVENT_ID = 0x1234567800000001
# "N" = one frame of N messages, "NxF" = F frames of N messages back to back. A frame holds at most 45
# messages with 20 per record (1500 byte MTU); larger frames are dropped by the Etherbone slave.
BURSTS = (os.environ.get("BURSTS") or "20 40 45 40x4").split()
MATCH_COUNTS = [int(x) for x in (os.environ.get("MATCH_COUNTS") or "24 32 40 48 64").split()]


@eb_test(timeout_us=5000000, skip=not HWINIT)
async def eb_overload_impl(env):
    """For each K (rules matching every message) and burst size (messages per frame, one record per 20
    messages, one cycle per record): does Etherbone traffic overflow eca_wb_event? Measurement, logs a table;
    fails only on setup problems. Requires HWINIT=1."""
    await env.start()
    table = []
    for k in MATCH_COUNTS:
        conds = [dict(id=EVENT_ID, mask=MASK64, offset=0, tag=i, flags=0xF, channel=1, num=0) for i in range(k)]
        await env.eca_ctl.program(conds, env.search_size)
        for spec in BURSTS:
            n, _, f = spec.partition("x")
            n, f = int(n), int(f or 1)
            m0, e0 = len(env.model.messages), len(env.eca.msgs)
            for _ in range(f):
                ms = env.msgs(n, event_id=EVENT_ID)
                recs = [eb_record([w for m in ms[i:i + 20] for w in m]) for i in range(0, n, 20)]
                await env.fab.send(eb_frame(recs), gap=10)
            await env.bus.flush()
            await env.drained()
            sent = env.model.messages[m0:]
            exp = [m.as_eca() for m in sent if not m.dropped]
            got = env.eca.msgs[e0:]
            bad = sum(g != e for g, e in zip(got, exp)) + abs(len(got) - len(exp))
            row = {"k": k, "burst": spec, "sent": len(sent), "refused": sum(m.dropped for m in sent),
                   "corrupted": bad}
            env.log.info(f"K={k:3d} burst={spec:>5}: {row}")
            table.append(row)
    save("overload", {"variant": VARIANT, "eca_fix": ECA_FIX, "rows": table,
                      "clk_per_word": env.word_rate()})


def save(name, data):
    os.makedirs(RESULTS, exist_ok=True)
    tag = f"_{VARIANT}" + (f"_eca_{ECA_FIX}" if ECA_FIX else "")
    with open(f"{RESULTS}/eca_eb_{name}{tag}.json", "w") as f:
        json.dump(data, f, indent=1)


# --- Etherbone tools over the TAP interface ----------------------------------------------------------------

class TapBridge:
    """tap0 (192.0.2.1, set up by tap-setup.sh) <-> WR fabric of the Etherbone slave (192.0.2.2).
    Ethernet frames for the slave's MAC go into the fabric unchanged (padded to 60 bytes); reply frames from
    the fabric source go back to tap0. The interface already exists, so no extra privileges are needed."""

    def __init__(self, env):
        import fcntl
        import struct as st
        self.env, self.dut = env, env.dut
        self.fd = os.open("/dev/net/tun", os.O_RDWR | os.O_NONBLOCK)
        fcntl.ioctl(self.fd, 0x400454CA, st.pack("16sH", TAP_IF.encode(), 0x0002 | 0x1000))   # IFF_TAP | IFF_NO_PI
        self.rx = self.tx = 0
        self._tasks = [cocotb.start_soon(self._to_fabric()), cocotb.start_soon(self._from_fabric())]

    def close(self):
        for t in self._tasks:
            t.kill()
        os.close(self.fd)

    async def _to_fabric(self):
        while True:
            try:
                frame = os.read(self.fd, 4096)
            except BlockingIOError:
                await ClockCycles(self.dut.clk_sys_i, 50)
                continue
            # only untagged IPv4 for the slave (ignore IPv6 router noise, VLAN subinterfaces, other hosts)
            if len(frame) < 34 or frame[:6] != EB_MAC.to_bytes(6, "big") or frame[12:14] != b"\x08\x00":
                continue
            if len(frame) < 60:
                frame += bytes(60 - len(frame))
            self.rx += 1
            await self.env.fab.send(frame)

    async def _from_fabric(self):
        d, buf, last = self.dut, bytearray(), 0
        while True:
            await RisingEdge(d.clk_sys_i)
            cyc = int(d.src_cyc_o.value)
            if cyc and int(d.src_stb_o.value) and int(d.src_adr_o.value) == 0:     # data words only
                v = d.src_dat_o.value
                # an ERR answer carries undefined data (e.g. an unmapped register in the unpatched tap);
                # hardware sends some value, the Etherbone status still marks the error
                word = int(v) if v.is_resolvable else int("".join(c if c in "01" else "0" for c in v.binstr), 2)
                buf += word.to_bytes(2, "big")
            if last and not cyc and len(buf) > 34:
                ip_len = int.from_bytes(buf[16:18], "big")           # drop the fabric's padding
                os.write(self.fd, bytes(buf[:14 + ip_len]))
                self.tx += 1
                buf = bytearray()
            elif not cyc:
                buf = bytearray()
            last = cyc


async def run_tool(env, cmd, timeout_s=120):
    """Run an Etherbone tool while the simulation keeps going; returns (rc, output)."""
    import subprocess
    import time
    env.log.info(f"$ {cmd}")
    p = subprocess.Popen(cmd, shell=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    t0 = time.time()
    while p.poll() is None:
        if time.time() - t0 > timeout_s:
            p.kill()
            raise AssertionError(f"timeout: {cmd}")
        await ClockCycles(env.dut.clk_sys_i, 100)
    out = p.stdout.read()
    for line in out.strip().splitlines():
        env.log.info(f"  | {line}")
    return p.returncode, out


@eb_test(xfail_orig=True, timeout_us=50000000, skip=not TAP)
async def eb_tools_impl(env):
    """The real Etherbone tools over the TAP interface: eb-ls finds the tap, eb-inject writes correct,
    partial, single-word and mixed (partial + full in one cycle) messages, eb-write writes one word, the
    patched eb-mon reads the statistics.
    The tap is then checked against the model as in every other test. Run with `make tools-test`."""
    await env.start()
    br = TapBridge(env)
    dev = "udp/192.0.2.2"
    T = TOOLS
    rc, out = await run_tool(env, f"{T}/eb-ls {dev}")
    assert rc == 0 and "eca07a2" in out.lower() and "8752bf45" in out.lower(), "eb-ls: tap or ECA input not found"
    dl = env.time_now() + 1_000_000_000
    steps = [f"{T}/eb-inject -n 3 {dev} 0x1234567800000001 {dl}",               # 3 correct messages
             f"{T}/eb-inject -n 2 -m one {dev} 0x1234567800000002 {dl}",        # 2 in one cycle
             f"{T}/eb-inject -w 5 {dev} 0x1234567800000003 {dl}",               # partial (5 words)
             f"{T}/eb-inject -w 1 -n 8 {dev} 0x1234567800000004 {dl}",          # 8 single-word cycles
             f"{T}/eb-write {dev} 0x7FFFFFF0/4 0xdeadbeef",                      # one word, as eb-write does
             f"{T}/eb-inject -n 2 {dev} 0x1234567800000005 {dl}",               # clean again
             # a 5-word partial and a full message in one cycle: the ECA input (and the tap) take the
             # 5 words plus 3 of the full message as one mixed message and discard the last 5 words
             f"{T}/eb-inject -p 5,8 {dev} 0x1234567800000006 {dl}"]
    for cmd in steps:
        rc, _ = await run_tool(env, cmd)
        assert rc == 0, f"failed: {cmd}"
    rc, out = await run_tool(env, f"{T}/eb-mon {dev} -k")
    assert rc == 0, "eb-mon -k failed"
    env.log.info(f"TAP frames: host->sim {br.rx}, sim->host {br.tx}")
    br.close()
    got = await env.check("Etherbone tools over TAP")
    # eb-mon must print what the registers hold
    assert f"# of messages     : {got['cnt']}" in out, "eb-mon message count differs from the tap register"
    if HAS_PARTIAL:
        assert f"# of partial msgs : {got['partial']} " in out, "eb-mon partial count differs from the tap register"
    elif IS_ORIG:
        assert "# of partial msgs : n/a" in out, "eb-mon must print n/a for the partial count on old gateware"
    save("tools", {"eb_mon": out, "tap": got})


@eb_test()
async def debug_unmapped_read_impl(env):
    """Debug: how does the tap's register block answer a read of an unmapped address (0x34 on the unpatched
    tap), and what happens to the following valid accesses? Logs ACK/ERR per access."""
    await env.start()
    t = env.tap
    for adr, what in ((0x34, "cnt_drop (unmapped in orig)"), (0x10, "cnt_msg lo"), (0x10, "cnt_msg lo"),
                      (0x2C, "cnt_late")):
        try:
            v = await t.read(adr)
            env.log.info(f"read 0x{adr:02x} {what}: ACK, data {v}")
        except ValueError:
            env.log.info(f"read 0x{adr:02x} {what}: ACK, data {t.dat_o.value.binstr} (undefined)")
            t.cyc.value = 0
            await ClockCycles(env.dut.clk_sys_i, 2)
        except AssertionError as e:
            env.log.info(f"read 0x{adr:02x} {what}: {e}")
