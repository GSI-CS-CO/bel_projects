"""eca_tap against the real eca_wb_event: directed scenarios SC 1..19 from the GHDL reference
(eca_tap_handover/ghdl_reference), a late-offset check and seeded random traffic.

The same tests run for every source variant, selected by the VARIANT environment variable (see
prep_variant.sh); a test only runs on variants that contain the feature it checks:
  orig     unpatched tap. Known flaws (SC 2, 3, 5-11, 22, crossbar handover and random traffic) are expect_fail.
  framing  framing fix, max reset value
  time     + time FIFO fix (narrower TIME_WINDOW)
  counters + cnt_drop (SC 13-19) and cnt_partial (SC 23-25); every other test then checks both as well
  wt       working tree, treated as the newest variant

Every check compares the tap's registers (full 64 bit) and the ECA's actual output with FramingModel,
see eca_tap_env.py.
"""

import os

import cocotb
from cocotb.triggers import ClockCycles

from eca_tap_env import (Env, VARIANT, IS_ORIG, since, ECA_FIX, FIFO, XBAR, TIME_WINDOW, CLR_MIN, CLR_MAX, CLR_MEAN, CLR_LATE,
                         CLR_DROP, CLR_PARTIAL, DIFF_MIN_GET, DIFF_MAX_GET, rng_for, guarded)

XFAIL_ORIG = {2, 3, 5, 6, 7, 8, 9, 10, 11, "random"}


def scenario(key, doc, needs="orig", timeout_us=20000, xfail=None):
    """Register fn(env) as a cocotb test if the current VARIANT has the feature of variant `needs`."""
    def deco(fn):
        if not since(needs):
            return fn
        xf = (IS_ORIG and key in XFAIL_ORIG) if xfail is None else xfail
        if isinstance(key, int):
            name = f"sc{key:02d}_{fn.__name__}"
        elif key == "random":
            name = fn.__name__
        else:                   # must differ from the function name, which the def statement rebinds
            name = f"{key}_{fn.__name__}"

        async def run(dut):
            env = Env(dut)

            async def body():
                await env.start()
                await fn(env)
            await guarded(body(), timeout_us)

        run.__name__ = run.__qualname__ = name
        run.__doc__ = doc
        globals()[name] = cocotb.test(expect_fail=xf)(run)
        return fn
    return deco


async def stall_eca(env):
    env.stall(True)
    await ClockCycles(env.dut.clk_sys_i, 20)


async def overflow(env, per_cycle=True, gap=1):
    """12 messages while the ECA output is stalled. The ECA holds 8, refuses 4."""
    await stall_eca(env)
    for _ in range(12):
        await env.msg(100, gap)
        if per_cycle:
            await env.ev.end_cycle()


async def drain(env):
    env.stall(False)
    await ClockCycles(env.dut.clk_sys_i, 800)


# --- SC 1..12: framing, valid for every variant -----------------------------------------------------

@scenario(1, "clean messages, one per cycle")
async def clean(env):
    await env.clean()
    await env.check("clean")


@scenario(2, "partial of 5 words, then clean")
async def partial5(env):
    await env.partial(5)
    await env.ev.end_cycle()
    await env.clean()
    await env.check("partial 5 then clean")


@scenario(3, "3 messages in one cycle at 1 word/clk")
async def three_b2b(env):
    for d in (100, 200, 300):
        await env.msg(d, gap=0)
    await env.ev.end_cycle()
    await env.check("3 msgs one cycle, 1 word/clk")


@scenario(4, "3 messages in one gapped cycle")
async def three_gapped(env):
    for d in (100, 200, 300):
        await env.msg(d)
    await env.ev.end_cycle()
    await env.check("3 msgs one cycle, gapped")


@scenario(5, "reads, then clean")
async def reads(env):
    for _ in range(3):
        await env.ev.read(1)
    await env.ev.end_cycle()
    await env.clean()
    await env.check("3 reads then clean")


@scenario(6, "a read inside a message")
async def read_inside(env):
    w = env.new_msg(100)
    await env.ev.words(w[:4])
    await env.ev.read(1)
    await env.ev.words(w[4:])
    await env.ev.end_cycle()
    for d in (200, 300):
        await env.msg(d)
        await env.ev.end_cycle()
    await env.check("read inside a message")


@scenario(7, "8 single-word cycles, then clean")
async def single_words(env):
    for word in env.new_msg(50):
        await env.ev.write(word)
        await env.ev.end_cycle()
    await env.clean()
    await env.check("8 single word cycles then clean")


@scenario(8, "partial, clear, then clean")
async def partial_clear(env):
    await env.partial(5)
    await env.ev.end_cycle()
    await env.clear(CLR_MIN | CLR_MAX | CLR_MEAN | CLR_LATE)
    await env.ev.tick(4)
    await env.clean()
    await env.check("partial, clear, clean")


@scenario(9, "partial, reset register, then clean")
async def partial_swreset(env):
    await env.partial(5)
    await env.ev.end_cycle()
    await env.sw_reset()
    await env.ev.tick(4)
    await env.clean()
    await env.check("partial, sw reset, clean")


@scenario(10, "partial of 4, then six clean")
async def partial4_six(env):
    await env.partial(4, delta=100)
    await env.ev.end_cycle()
    await env.clean()
    await env.clean()
    await env.check("partial 4, six clean")


@scenario(11, "capture enabled mid-message in an open cycle")
async def capture_mid(env):
    await env.set_capture(False)
    w = env.new_msg(100)
    await env.ev.words(w[:4])
    await env.set_capture(True)
    await env.ev.words(w[4:])
    await env.msg(200)
    await env.msg(300)
    await env.ev.end_cycle()
    await env.check("capture enabled mid-message")


@scenario(12, "12 messages while the ECA is stalled")
async def stalled12(env):
    await overflow(env)
    await env.check("12 sent while ECA stalled")


@scenario(21, "late counter with an offset, including a negative difference")
async def late_offset(env):
    await env.set_offset_late(250)
    for d in (100, 200, 300, -50):
        await env.msg(d)
        await env.ev.end_cycle()
    await env.check("late offset 250")


@scenario(22, "max with only late messages must be the largest (negative) difference. Unpatched flaw: "
          "max resets to all ones = -1, not to the most negative value, so it stays -1. Fixed by "
          "the framing commit", xfail=IS_ORIG)
async def max_all_late(env):
    for d in (-3000, -2000, -1000):   # far from 0, so -1 is outside every tolerance window
        await env.msg(d)
        await env.ev.end_cycle()
    await env.check("all late")
    last = env.model.messages[-1]          # the -1000 message has the largest difference
    lo, hi = env.model.diff_range(last)
    got = await env.ctrl.read64(DIFF_MAX_GET)
    assert lo <= got <= hi, f"max = {got}, largest difference is {lo}..{hi}"


@scenario("cal", "time FIFO: t_tap - t_acc (tap time sample vs. bus acceptance) stays inside TIME_WINDOW")
async def time_window(env):
    rng = rng_for(99)
    lags = []
    for _ in range(int(os.environ.get("CAL_MSGS") or 200)):
        await env.ev.tick(rng.randint(0, 9))           # vary the phase against clk_ref and the FIFO push
        await env.msg(1000, gap=rng.randint(0, 2))
        await env.ev.end_cycle(idle=rng.randint(1, 4))
        await env.ev.tick(8)
        m = env.model.messages[-1]
        diff = await env.ctrl.read64(DIFF_MIN_GET)
        lags.append(m.deadline - m.t_acc - diff)
        await env.clear(CLR_MIN)
    env.log.info(f"[{VARIANT}/{FIFO}] t_tap - t_acc over {len(lags)} messages: min {min(lags)} ns, "
                 f"max {max(lags)} ns, values {sorted(set(lags))}; TIME_WINDOW {TIME_WINDOW}")
    lo, hi = TIME_WINDOW
    assert lo <= min(lags) and max(lags) <= hi, f"lag {min(lags)}..{max(lags)} ns outside {TIME_WINDOW}"


# --- SC 13..19: drop counter ------------------------------------------------------------------------

@scenario(13, "overflow, one message per cycle", "counters")
async def ovf_per_cycle(env):
    await overflow(env)
    await env.check("overflow, one msg per cycle")


@scenario(14, "overflow inside one cycle at 1 word/clk", "counters")
async def ovf_b2b(env):
    await overflow(env, per_cycle=False, gap=0)
    await env.ev.end_cycle()
    await env.check("overflow inside one cycle, 1 word/clk")


@scenario(15, "overflow inside one gapped cycle", "counters")
async def ovf_gapped(env):
    await overflow(env, per_cycle=False, gap=1)
    await env.ev.end_cycle()
    await env.check("overflow inside one cycle, gapped")


@scenario(16, "overflow with a partial at the end", "counters")
async def ovf_partial_tail(env):
    await overflow(env, per_cycle=False, gap=1)
    await env.partial(5)
    await env.ev.end_cycle()
    await env.check("overflow, partial tail")


@scenario(17, "overflow, drain, then clean", "counters")
async def ovf_drain_clean(env):
    await overflow(env)
    await drain(env)
    await env.clean()
    await env.check("overflow, drain, 3 clean")


@scenario(18, "clear b4 zeroes only the drop count", "counters")
async def clear_drop_only(env):
    await overflow(env)
    await drain(env)
    await env.clear(CLR_DROP)
    await env.ev.tick(4)
    await env.clean()
    await env.check("clear b4 only")


@scenario(19, "capture off during overflow", "counters")
async def ovf_capture_off(env):
    await env.set_capture(False)
    await overflow(env)
    await drain(env)
    await env.set_capture(True)
    await env.clean()
    await env.check("capture off during overflow")


# --- SC 23..25: partial counter --------------------------------------------------------------------------

@scenario(23, "partial counter: partials of 1..7 words, a partial after 1 and 2 messages in one cycle, a "
          "16-word cycle, a read-only cycle and an aborted cycle", "counters")
async def partial_count(env):
    for n in range(1, 8):                       # 7 partials, one per cycle
        await env.partial(n)
        await env.ev.end_cycle()
    await env.msg(100)                          # 8 + 3 words: one message, one partial
    await env.partial(3)
    await env.ev.end_cycle()
    await env.msg(200, gap=0)                   # 16 words at 1 word/clk: two messages, no partial
    await env.msg(300, gap=0)
    await env.ev.end_cycle()
    await env.ev.read(1)                        # reads only: no words, no partial
    await env.ev.read(1)
    await env.ev.end_cycle()
    await env.partial(6, gap=0)                 # CYC drops before the last responses: still a partial
    await env.ev.end_cycle(abort=True)
    await env.ev.flush()
    await env.clean()
    await env.check("partial counter")
    assert env.model.partial == 9, f"scenario should produce 9 partials, model has {env.model.partial}"


@scenario(24, "partial counter: not counted with capture off; clear b5 zeroes only the partial count", "counters")
async def partial_capture_clear(env):
    await env.set_capture(False)
    await env.partial(5)
    await env.ev.end_cycle()
    await env.set_capture(True)
    for n in (2, 4):
        await env.partial(n)
        await env.ev.end_cycle()
    await env.clean()
    await env.check("partial with capture off, then on")
    await env.clear(CLR_PARTIAL)
    await env.ev.tick(4)
    await env.partial(7)
    await env.ev.end_cycle()
    await env.check("partial after clear b5")


@scenario(25, "partial counter: the reset register clears it, a partial in a refused cycle (ECA full) counts",
          "counters")
async def partial_reset_refused(env):
    await env.partial(3)
    await env.ev.end_cycle()
    await env.sw_reset()
    await env.ev.tick(4)
    await overflow(env, per_cycle=False, gap=1)  # the ECA refuses the last messages, ERR until CYC falls
    await env.partial(5)
    await env.ev.end_cycle()
    await env.check("partial after reset, partial in a refused cycle")


# --- ECA defect pin -----------------------------------------------------------------------------------

@scenario("eca", "eca_wb_event must emit exactly the messages it ACKed, also after its output was stalled. "
          "Expected to fail until the eca_wb_event buffer defect is fixed (see ECA_FIX)",
          xfail=not ECA_FIX)
async def overflow_content(env):
    await stall_eca(env)
    for d in range(6):          # 6 > 4 slots: with the defect all are ACKed and some get overwritten
        await env.msg(100 + d)
        await env.ev.end_cycle()
    await env.check("ECA content after stalled burst", content=True)


# --- random traffic (SC 20 in the reference) --------------------------------------------------------

RANDOM_SEEDS = [int(s) for s in (os.environ.get("RANDOM_SEEDS") or "1 2 3 4 5 6 7 8").split()]
RANDOM_ITERS = int(os.environ.get("RANDOM_ITERS") or 1500)


async def random_loop(env, rng, master, iters):
    ri = rng.randint
    for _ in range(iters):
        for _ in range(ri(1, 3)):
            await env.msg(ri(-200, 2000), gap=ri(0, 2), master=master)
        if ri(0, 3) == 0:
            await env.partial(ri(1, 7), gap=ri(0, 1), master=master)
        if ri(0, 7) == 0:
            await master.read(ri(0, 1))
        # mostly a proper cycle end, sometimes CYC drops without waiting for the last response
        await master.end_cycle(idle=ri(1, 4), abort=ri(0, 7) == 0)


def make_random(seed):
    async def random_traffic(env):
        rng = rng_for(seed)
        stall = env.random_stall(rng)
        await random_loop(env, rng, env.ev, RANDOM_ITERS)
        stall.stop()
        await env.check(f"random traffic, seed {seed}")
    random_traffic.__name__ = f"random_seed{seed}"
    return random_traffic


for _seed in RANDOM_SEEDS:
    scenario("random", "random traffic with ECA stall toggling, partials, reads and short CYC gaps",
             timeout_us=200000)(make_random(_seed))


# --- crossbar: two masters (XBAR=1) -----------------------------------------------------------------

if XBAR:
    @scenario("xbar", "master 1 ends its cycle with a partial while master 2 already waits: the crossbar "
              "must drop CYC between them, otherwise tap and ECA would merge the two",
              xfail=IS_ORIG)
    async def handover_partial(env):
        async def m1():
            await env.partial(5, master=env.ev)
            await env.ev.end_cycle(idle=0)
            await env.ev.tick(30)
            await env.clean()

        async def m2():
            await env.ev2.tick(3)          # master 1's cycle is open, master 2 requests and is stalled
            for d in (400, 500):
                await env.msg(d, gap=0, master=env.ev2)
            await env.ev2.end_cycle()

        t1, t2 = cocotb.start_soon(m1()), cocotb.start_soon(m2())
        await t1
        await t2
        await env.check("handover after partial")

    @scenario("xbar", "both masters send full messages back to back at 1 word/clk, competing every cycle")
    async def b2b_both(env):
        async def run(master, base):
            for i in range(10):
                await env.msg(base + i, gap=0, master=master)
                await master.end_cycle(idle=0)

        t1, t2 = cocotb.start_soon(run(env.ev, 100)), cocotb.start_soon(run(env.ev2, 1000))
        await t1
        await t2
        await env.check("both masters back to back")

    def make_random2(seed):
        async def random_two_masters(env):
            rng1, rng2 = rng_for(seed), rng_for(seed + 1000)
            stall = env.random_stall(rng_for(seed + 2000))
            t1 = cocotb.start_soon(random_loop(env, rng1, env.ev, RANDOM_ITERS // 2))
            t2 = cocotb.start_soon(random_loop(env, rng2, env.ev2, RANDOM_ITERS // 2))
            await t1
            await t2
            stall.stop()
            await env.check(f"random traffic from two masters, seed {seed}")
        random_two_masters.__name__ = f"random2_seed{seed}"
        return random_two_masters

    for _seed in RANDOM_SEEDS:
        scenario("random", "random traffic from both masters at once through the crossbar, ECA stall "
                 "toggling", timeout_us=200000)(make_random2(_seed))
