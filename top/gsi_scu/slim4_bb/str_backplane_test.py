#!/usr/bin/env python3
"""
Hardware test for scu4slim_bb (SCU4.1 + blackbox) on the STR backplane v4.

Checks the backplane bus direction fix in top/gsi_scu/slim4_bb/scu4slim.vhd:
  - A_D (D bus, slots L2/L3) is driven only when blackbox front_out(67) = 1
    and A_RnW = not front_out(67) switches the SCU4.1 data drivers.
  - A_A (A bus, slots R1/R2) is driven only when front_out(68) = 1
    and ADR_TO_SCUB = front_out(68) switches the SCU4.1 address drivers.
  - BS lines (slots L1/R3) are always outputs.

The blackbox sits in the SCU itself as virtual SCU bus slave 14. All access
goes through the SCU bus master (GSI 0x651 / 0x9602eb6f) with 16 bit
big-endian cycles, the same way the blackbox python package does it.

Test steps
  1. identity   CID system/group and echo register of the virtual slave
  2. blackbox   version, platform, frontend plugin (must be str_backplane,
                i.e. the SCU runs standalone, is_rmt = 1)
  3. backplane  cardlet IDs read by the blackbox from the backplane AVR,
                D/A bus direction bits compared to the cardlet set.
                All IDs 0xFF and both directions "in" means the AVR UART
                does not answer (R92/R93 are DNI on the backplane).
  4. loopback   (--drive) output cardlets read back their own FPGA pins
                (ibpl_out: internal_in = front_in). On a bus switched to
                output the readback must follow the driven pattern; on a bus
                switched to input the FPGA must not drive (readback must not
                follow). BS slots read back internally only (no pin test).
  5. link       (--drive --link OUT=IN) external cable from an output channel
                to an input channel. This is the only end-to-end test of the
                SCU4.1 driver direction switches.
  6. lemo       (--lemo OUT=IN) external cable from a front LEMO output
                (LEMO_OUT_0..3, virtual 56..59) to a front LEMO input
                (LEMO_IN_0..1, virtual 60..61). In standalone mode the LEMO
                outputs and their LEDs are driven by the blackbox; older
                gateware drives them from the SCU GPIO.
  Extra modes: --watch (print inputs), --toggle (blink outputs for a scope).

--drive switches the blackbox user plugin to gpio and toggles real outputs.
Do not run it on a system in operation. The previous user plugin, proc
plugin selection and output register are restored at the end.

Examples (on the SCU):
  ./str_backplane_test.py dev/wbm0
  ./str_backplane_test.py dev/wbm0 --drive
  ./str_backplane_test.py dev/wbm0 --drive --link L3.1=R1.1 --link L2.4=R2.2
  ./str_backplane_test.py dev/wbm0 --lemo 0=0 --lemo 3=1
  ./str_backplane_test.py tcp/scuxl1234 --cli --watch
Offline self-test of the script logic:
  ./str_backplane_test.py --sim L2=out,L3=out,R1=in --drive --link L3.1=R1.1 --yes
  ./str_backplane_test.py --sim L2=out --lemo 0=0 --lemo 2=1 --yes
"""

import argparse
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

# ---------------------------------------------------------------- constants

GSI_VENDOR = 0x651
SCUB_MASTER_DEVICE = 0x9602EB6F
BB_SLOT = 14                       # virtual slave: slave nr 0xE -> nSCUB_Slave_Sel(12) (wb_scu_bus.vhd)
SLOT_STRIDE = 0x20000              # bytes per SCU bus slot

# SCU bus slave standard registers (word addresses)
REG_CID_SYSTEM = 0x0004
REG_CID_GROUP = 0x0005
REG_ECHO = 0x0010
EXP_CID_SYSTEM = 55                # wb_irq_scu_bus.vhd: CID_System
EXP_CID_GROUP = 130                # wb_irq_scu_bus.vhd: CID_Group (SCU4.1)

# blackbox registers, platform "scu" (blackbox_config.json)
REG_BB_VERSION = 0x0200
REG_BB_PLATFORM_VARIANT = 0x0201
REG_BB_STATUS = 0x0202
REG_BB_FRONTEND = 0x0203
REG_BB_FE_STATUS = 0x0210          # 8 words (FRONTEND_STATUS_BITS = 128)
REG_BB_USER_SEL = 0x0220
BB_STATUS_BITS = ["FRONTEND_ERROR", "FRONTEND_DEFAULT", "PROC_DEFAULT", "USER_DEFAULT"]
PLATFORM_SCU = 1
FRONTEND_STR_BACKPLANE = 7         # tr_backplane_v4
FRONTEND_SCU41 = 3                 # scu_standalone/scu41 (SCU bus mode)

# gpio user plugin
USER_GPIO = 1
GPIO_PROC_SEL = 0x1000             # 4 bits per virtual signal, 16 words
GPIO_PROC_DEFAULT = 0x1040
GPIO_IN = 0x1050                   # 4 words
GPIO_OUT = 0x1060                  # 4 words
NR_VIRT = 64
PROC_BITS = 4
PROC_PASS = 1
NR_PROC_WORDS = NR_VIRT * PROC_BITS // 16
NR_IO_WORDS = NR_VIRT // 16

# STR backplane v4 (tr_backplane_v4.pdf p.3) and str_backplane_config.json
SLOTS = ["L1", "L2", "L3", "R1", "R2", "R3"]
SLOT_BUS = ["BS", "D", "D", "A", "A", "BS"]
SLOT_LINES = [
    ["BS12", "BS7", "BS11", "BS8", "BS10", "BS9"],
    ["D5", "D1", "D4", "D0", "D3", "D2"],
    ["D15", "D10", "D14", "D11", "D13", "D12"],
    ["A11", "A9", "A13", "A7", "A15", "A5"],
    ["A8", "A10", "A6", "A12", "A4", "A14"],
    ["BS3", "BS6", "BS2", "BS5", "BS1", "BS4"],
]
CARDLET_EMPTY_ID = 0xFF

# Front LEMOs: platforms_reference.tex front I/O 69..74 -> virtual 56..61,
# i.e. an imaginary 8th cardlet (slot index 7): channels 0..3 out, 4..5 in.
LEMO_SLOT = 7
NR_LEMO_OUT = 4
NR_LEMO_IN = 2

# Fallback if str_backplane_config.json is not found: id -> (plugin, device, ios)
BUILTIN_CARDLETS = {
    0xFF: ("empty", "default", ["nc"] * 6),
    7: ("typ_in", "digin", ["in"] * 6),
    9: ("typ_in", "optoin", ["in"] * 6),
    3: ("inverted_in", "lemoin", ["in"] * 6),
    4: ("lwl_in", "lwlin", ["in"] * 6),
    5: ("typ_out", "lwlout", ["out"] * 6),
    6: ("typ_out", "lemoout", ["out"] * 6),
    8: ("typ_out", "ssrout", ["out"] * 6),
    10: ("typ_out", "balout", ["out"] * 6),
}


def virt(slot, ch):
    """Virtual IO number of cardlet channel (frontend: slice(internal_*, 8, slot))."""
    return 8 * slot + ch


def load_cardlet_table():
    here = Path(__file__).resolve().parent
    cfg = here / "../../../ip_cores/blackbox/python/blackbox/frontend_plugins/str_backplane_config.json"
    try:
        with open(cfg) as f:
            data = json.load(f)
    except OSError:
        return BUILTIN_CARDLETS
    table = {}
    for pname, plugin in data["cardlet_plugins"].items():
        for dname, dev in plugin["devices"].items():
            table[dev["id"]] = (pname, dname, plugin.get("ios", ["nc"] * 6))
    return table


# ---------------------------------------------------------------- access

class CommError(Exception):
    pass


class EbPyComm:
    """Access via the ebPy module, like blackbox/slavecomm_scu.py."""

    def __init__(self, dev, slot):
        import eb                                      # noqa: E402
        from ebdef import ebFormat                     # noqa: E402
        self.fmt = ebFormat.EB_DATA16 | ebFormat.EB_BIG_ENDIAN
        self.eb = eb.EbWrapper()
        if not self.eb.connect(dev):
            raise CommError(f"cannot connect to {dev}")
        bus = self.eb.findById(GSI_VENDOR, SCUB_MASTER_DEVICE)
        if not bus:
            raise CommError("SCU bus master not found")
        self.base = bus + SLOT_STRIDE * slot

    def read(self, addr):
        r = self.eb.readCycleEx([self.base + 2 * addr], self.fmt)
        if not r:
            raise CommError(f"read 0x{addr:04x} failed")
        return r[0] & 0xFFFF

    def write(self, addr, value):
        if self.eb.writeEx(self.base + 2 * addr, value & 0xFFFF, self.fmt) is False:
            raise CommError(f"write 0x{addr:04x} failed")


class CliComm:
    """Access via eb-find / eb-read / eb-write (etherbone-core tools)."""

    def __init__(self, dev, slot, scub_base=None):
        for tool in ("eb-read", "eb-write") + (() if scub_base is not None else ("eb-find",)):
            if shutil.which(tool) is None:
                raise CommError(f"{tool} not found in PATH")
        self.dev = dev
        if scub_base is None:
            out = self._run(["eb-find", dev, hex(GSI_VENDOR), hex(SCUB_MASTER_DEVICE)])
            scub_base = int(out.split()[0], 0)
        self.base = scub_base + SLOT_STRIDE * slot

    @staticmethod
    def _run(cmd):
        p = subprocess.run(cmd, capture_output=True, text=True)
        if p.returncode != 0:
            raise CommError(f"{' '.join(cmd)}: {p.stderr.strip() or p.returncode}")
        return p.stdout

    def read(self, addr):
        out = self._run(["eb-read", "-q", "-b", self.dev, f"0x{self.base + 2 * addr:x}/2"])
        return int(out.split()[-1], 16) & 0xFFFF

    def write(self, addr, value):
        self._run(["eb-write", "-q", "-b", self.dev, f"0x{self.base + 2 * addr:x}/2", f"0x{value & 0xFFFF:x}"])


class SimComm:
    """
    Register model of the blackbox + scu4slim.vhd for an offline test of this
    script. Spec: "L2=out,L3=out,R1=in" (kinds: out, in, empty, <id>),
    optional "nocomm" (AVR UART missing), optional "contention" (FPGA drives
    A_D/A_A regardless of direction, i.e. the old bug).
    """

    def __init__(self, spec, links, table, lemo_links=()):
        self.table = table
        self.types = [CARDLET_EMPTY_ID] * 6
        self.nocomm = False
        self.contention = False
        kind_ids = {"out": 6, "in": 7, "empty": CARDLET_EMPTY_ID}
        for item in filter(None, spec.split(",")):
            if item == "nocomm":
                self.nocomm = True
                continue
            if item == "contention":
                self.contention = True
                continue
            name, kind = item.split("=")
            self.types[SLOTS.index(name.upper())] = kind_ids.get(kind, None) or int(kind, 0)
        self.links = links                 # list of ((slot, ch), (slot, ch))
        self.lemo_links = lemo_links       # list of (out 0..3, in 0..1)
        self.regs = {REG_CID_SYSTEM: EXP_CID_SYSTEM, REG_CID_GROUP: EXP_CID_GROUP,
                     REG_BB_VERSION: 0x0012, REG_BB_PLATFORM_VARIANT: PLATFORM_SCU << 8,
                     REG_BB_STATUS: 0, REG_BB_FRONTEND: FRONTEND_STR_BACKPLANE,
                     REG_BB_USER_SEL: 9}

    def _ios(self, s):
        t = self.types[s] if not self.nocomm else CARDLET_EMPTY_ID
        return self.table.get(t, ("?", "?", ["nc"] * 6))[2]

    def _dirs(self):
        if self.nocomm:
            return 0, 0
        ok = [all(x == "out" for x in self._ios(s)) or self.types[s] == CARDLET_EMPTY_ID for s in range(6)]
        return int(ok[1] and ok[2]), int(ok[3] and ok[4])

    def _bit(self, base, n):
        return (self.regs.get(base + n // 16, 0) >> (n % 16)) & 1

    def _pin(self, s, ch, dirs):
        """Level on the FPGA pad of an output cardlet channel."""
        drive = self._bit(GPIO_OUT, virt(s, ch))
        bus = SLOT_BUS[s]
        if bus == "BS":
            return drive                     # internal loopback
        driven = (dirs[0] if bus == "D" else dirs[1]) or self.contention
        return drive if driven else 0        # 10k pull-downs on the backplane

    def read(self, addr):
        if REG_BB_FE_STATUS <= addr < REG_BB_FE_STATUS + 8:
            w = addr - REG_BB_FE_STATUS
            types = [CARDLET_EMPTY_ID] * 6 if self.nocomm else self.types
            if w < 3:
                return types[2 * w] | (types[2 * w + 1] << 8)
            if w == 6:
                return sum(1 << s for s in range(6) if types[s] not in self.table)
            if w == 7:
                d, a = self._dirs()
                return (a << 15) | (d << 14)
            return 0
        if GPIO_IN <= addr < GPIO_IN + NR_IO_WORDS:
            if self.regs[REG_BB_USER_SEL] != USER_GPIO:
                return 0
            dirs = self._dirs()
            word = 0
            for n in range((addr - GPIO_IN) * 16, (addr - GPIO_IN) * 16 + 16):
                s, ch = divmod(n, 8)
                if (s >= 6 and s != LEMO_SLOT) or ch >= 6:
                    continue
                if ((self.regs.get(GPIO_PROC_SEL + n // 4, 0) >> (4 * (n % 4))) & 0xF) != PROC_PASS:
                    continue
                if s == LEMO_SLOT:
                    if ch < NR_LEMO_OUT:            # front_in(72:69) = front_out(72:69) feedback
                        val = self._bit(GPIO_OUT, n)
                    else:                           # cable from a LEMO output
                        val = int(any(self._bit(GPIO_OUT, virt(LEMO_SLOT, o))
                                      for o, i in self.lemo_links if i == ch - NR_LEMO_OUT))
                    word |= val << (n % 16)
                    continue
                ios = self._ios(s)
                val = 0
                if ios[ch] == "out":
                    val = self._pin(s, ch, dirs)
                elif ios[ch] == "in":
                    for (os_, och), (is_, ich) in self.links:
                        if (is_, ich) == (s, ch) and self._ios(os_)[och] == "out":
                            bus_in_ok = SLOT_BUS[s] != "BS" and not (dirs[0] if SLOT_BUS[s] == "D" else dirs[1])
                            val = self._pin(os_, och, dirs) if bus_in_ok else 0
                word |= val << (n % 16)
            return word
        return self.regs.get(addr, 0)

    def write(self, addr, value):
        self.regs[addr] = value & 0xFFFF


# ---------------------------------------------------------------- reporting

class Report:
    def __init__(self):
        self.counts = {"PASS": 0, "FAIL": 0, "WARN": 0, "SKIP": 0, "INFO": 0}

    def __call__(self, level, msg):
        self.counts[level] += 1
        print(f"  [{level}] {msg}")

    @staticmethod
    def section(title):
        print(f"\n== {title}")


# ---------------------------------------------------------------- tester

class BackplaneTest:
    def __init__(self, comm, report, table):
        self.c = comm
        self.r = report
        self.table = table
        self.types = [CARDLET_EMPTY_ID] * 6
        self.kinds = ["empty"] * 6
        self.d_out = self.a_out = False
        self.saved = None

    # ---- helpers
    def read_words(self, base, n):
        return [self.c.read(base + i) for i in range(n)]

    def write_words(self, base, words):
        for i, w in enumerate(words):
            self.c.write(base + i, w)

    def bus_out(self, slot):
        bus = SLOT_BUS[slot]
        return True if bus == "BS" else (self.d_out if bus == "D" else self.a_out)

    def slot_desc(self, s):
        t = self.types[s]
        name = self.table.get(t, (None, None))[:2]
        name = f"{name[0]}/{name[1]}" if name[0] else "unknown ID"
        return f"{SLOTS[s]} ({SLOT_BUS[s]} bus) id 0x{t:02X} {name}"

    # ---- 1
    def test_identity(self):
        Report.section("1  virtual SCU bus slave 14")
        sysid, grp = self.c.read(REG_CID_SYSTEM), self.c.read(REG_CID_GROUP)
        ok = (sysid, grp) == (EXP_CID_SYSTEM, EXP_CID_GROUP)
        self.r("PASS" if ok else "FAIL", f"CID system {sysid}, group {grp} (expected {EXP_CID_SYSTEM}/{EXP_CID_GROUP})")
        old = self.c.read(REG_ECHO)
        bad = []
        for pattern in (0xA5A5, 0x5A5A, 0xFFFF, 0x0000):
            self.c.write(REG_ECHO, pattern)
            got = self.c.read(REG_ECHO)
            if got != pattern:
                bad.append(f"0x{pattern:04x}->0x{got:04x}")
        self.c.write(REG_ECHO, old)
        self.r("FAIL" if bad else "PASS", "echo register " + (", ".join(bad) if bad else "ok"))

    # ---- 2
    def test_blackbox(self):
        Report.section("2  blackbox")
        ver = self.c.read(REG_BB_VERSION)
        pv = self.c.read(REG_BB_PLATFORM_VARIANT)
        st = self.c.read(REG_BB_STATUS)
        fe = self.c.read(REG_BB_FRONTEND)
        user = self.c.read(REG_BB_USER_SEL)
        flags = [n for i, n in enumerate(BB_STATUS_BITS) if st & (1 << i)]
        self.r("INFO", f"version {ver >> 4}.{ver & 0xF}, status 0x{st:02x} {' '.join(flags)}, user plugin {user}")
        self.r("PASS" if (pv >> 8) == PLATFORM_SCU else "FAIL", f"platform {pv >> 8} variant {pv & 0xFF} (expected platform {PLATFORM_SCU} = scu)")
        if fe == FRONTEND_STR_BACKPLANE:
            self.r("PASS", "frontend plugin 7 = str_backplane/tr_backplane_v4 (standalone, is_rmt = 1)")
            return True
        # register = raw select input {is_rmt, rear_in(1), rear_in(0)} (scu4slim.vhd, wb_irq_scu_bus.vhd)
        is_rmt, rear = (fe >> 2) & 1, fe & 3
        why = f"select {fe} = is_rmt {is_rmt}, rear_in(1:0) {rear:02b}"
        if not is_rmt:
            why += ": the SCU detected an SCU bus backplane (DTACK seen), blackbox not in standalone mode"
        if rear != 3:
            why += ("; rear_in(1:0) must be 11 for str_backplane. Rear_In0/1 (SCU4.1 rear connector 9A/8A, "
                    "10k pull-ups R71/R72 behind level shifter U22, OE = nIO_enable) are pulled low")
        if st & 2:
            why += "; unknown select, the blackbox runs the DEFAULT frontend (scu_standalone)"
        self.r("FAIL", f"frontend plugin {fe}, expected {FRONTEND_STR_BACKPLANE} ({why})")
        return False

    # ---- 3
    def read_frontend(self):
        w = self.read_words(REG_BB_FE_STATUS, 8)
        types = [(w[s // 2] >> (8 * (s % 2))) & 0xFF for s in range(6)]
        # HDL: word 6 = default selected, word 7 = errors + bus dirs.
        # (frontend_str_backplane.py reads them swapped.)
        default = [bool(w[6] & (1 << s)) for s in range(6)]
        error = [bool(w[7] & (1 << s)) for s in range(6)]
        return types, default, error, bool(w[7] & 0x4000), bool(w[7] & 0x8000)

    def kind_of(self, t):
        if t == CARDLET_EMPTY_ID:
            return "empty"
        if t not in self.table:
            return "unknown"
        ios = self.table[t][2]
        if all(x == "out" for x in ios):
            return "out"
        if all(x == "in" for x in ios):
            return "in"
        return "mixed"

    def test_backplane(self, settle):
        Report.section("3  backplane cardlets and bus direction")
        # cardlet IDs are polled from the AVR in a loop, wait for a stable read
        deadline = time.time() + settle
        prev = None
        while True:
            cur = self.read_frontend()
            if cur == prev or time.time() > deadline:
                break
            prev = cur
            time.sleep(0.3)
        self.types, default, error, self.d_out, self.a_out = cur
        self.kinds = [self.kind_of(t) for t in self.types]
        for s in range(6):
            extra = (" DEFAULT-PLUGIN" if default[s] else "") + (" ERROR" if error[s] else "")
            self.r("INFO", f"{self.slot_desc(s)}: {self.kinds[s]}{extra}  lines {','.join(SLOT_LINES[s])}")
        self.r("INFO", f"bus direction: D {'out' if self.d_out else 'in'} (front_out 67), "
                       f"A {'out' if self.a_out else 'in'} (front_out 68)")

        if all(t == CARDLET_EMPTY_ID for t in self.types) and not self.d_out and not self.a_out:
            self.r("FAIL", "no cardlet enumerated: the AVR does not answer on SERIAL_CB_OUT1/IN1. "
                           "Check R92/R93 on the backplane (DNI in tr_backplane_v4) and the AVR firmware")
            return False

        def out_ok(s):
            return self.kinds[s] == "out" or self.types[s] == CARDLET_EMPTY_ID
        exp_d, exp_a = out_ok(1) and out_ok(2), out_ok(3) and out_ok(4)
        for bus, got, exp, slots in (("D", self.d_out, exp_d, (1, 2)), ("A", self.a_out, exp_a, (3, 4))):
            why = " and ".join(f"{SLOTS[s]}={self.kinds[s]}" for s in slots)
            self.r("PASS" if got == exp else "FAIL",
                   f"{bus} bus {'out' if got else 'in'}, expected {'out' if exp else 'in'} ({why})")
            if not exp and any(self.kinds[s] == "out" for s in slots):
                self.r("WARN", f"output cardlet on the {bus} bus cannot drive: the other slot on that bus "
                               f"is not output-only (hardware limit, one direction per bus)")
        for s in (0, 5):
            if self.kinds[s] in ("in", "mixed"):
                self.r("WARN", f"{SLOTS[s]} has an input cardlet, but the BS lines are output-only on the SCU4.1")
        for s in range(6):
            if default[s] and self.types[s] != CARDLET_EMPTY_ID:
                self.r("WARN", f"{SLOTS[s]}: cardlet ID 0x{self.types[s]:02X} unknown to the gateware, default plugin used")
        return True

    # ---- gpio setup / restore
    def gpio_setup(self, lemo=False):
        self.saved = {
            "user": self.c.read(REG_BB_USER_SEL),
            "proc": self.read_words(GPIO_PROC_SEL, NR_PROC_WORDS) if self.c.read(REG_BB_USER_SEL) == USER_GPIO else None,
            "out": self.read_words(GPIO_OUT, NR_IO_WORDS) if self.c.read(REG_BB_USER_SEL) == USER_GPIO else None,
        }
        self.c.write(REG_BB_USER_SEL, USER_GPIO)
        time.sleep(0.05)
        if self.c.read(REG_BB_USER_SEL) != USER_GPIO or self.c.read(REG_BB_STATUS) & (1 << 3):
            raise CommError("cannot switch the blackbox user plugin to gpio")
        self.write_words(GPIO_OUT, [0] * NR_IO_WORDS)
        proc = [0] * NR_PROC_WORDS
        for s in range(6):
            if self.kinds[s] in ("out", "in", "mixed"):
                for ch in range(6):
                    n = virt(s, ch)
                    proc[n // 4] |= PROC_PASS << (PROC_BITS * (n % 4))
        if lemo:
            for ch in range(NR_LEMO_OUT + NR_LEMO_IN):
                n = virt(LEMO_SLOT, ch)
                proc[n // 4] |= PROC_PASS << (PROC_BITS * (n % 4))
        self.write_words(GPIO_PROC_SEL, proc)

    def gpio_restore(self):
        if self.saved is None:
            return
        Report.section("restore")
        self.write_words(GPIO_OUT, self.saved["out"] or [0] * NR_IO_WORDS)
        self.write_words(GPIO_PROC_SEL, self.saved["proc"] or [0] * NR_PROC_WORDS)
        self.c.write(REG_BB_USER_SEL, self.saved["user"])
        self.r("INFO", f"user plugin {self.saved['user']} restored")
        self.saved = None

    def drive(self, chans_values):
        out = [0] * NR_IO_WORDS
        for (s, ch), v in chans_values.items():
            if v:
                n = virt(s, ch)
                out[n // 16] |= 1 << (n % 16)
        self.write_words(GPIO_OUT, out)

    def sample(self):
        w = self.read_words(GPIO_IN, NR_IO_WORDS)
        return lambda s, ch: (w[virt(s, ch) // 16] >> (virt(s, ch) % 16)) & 1

    # ---- 4
    def test_loopback(self):
        Report.section("4  output readback (FPGA pins A_D/A_A, internal for BS)")
        outs = [(s, ch) for s in range(6) if self.kinds[s] == "out" for ch in range(6)]
        if not outs:
            self.r("SKIP", "no output cardlet inserted")
            return
        active = [c for c in outs if self.bus_out(c[0])]
        released = [c for c in outs if not self.bus_out(c[0])]

        if active:
            patterns = [{c: 0 for c in active}, {c: 1 for c in active}]
            for c in active:
                patterns.append({x: int(x == c) for x in active})
                patterns.append({x: int(x != c) for x in active})
            errors = {}
            for p in patterns:
                self.drive(p)
                time.sleep(0.002)
                rd = self.sample()
                for c, v in p.items():
                    if rd(*c) != v:
                        errors.setdefault(c, set()).add((v, rd(*c)))
            self.drive({})
            for s in sorted({c[0] for c in active}):
                bad = {c: e for c, e in errors.items() if c[0] == s}
                kind = "internal loopback" if SLOT_BUS[s] == "BS" else f"pin readback, {SLOT_BUS[s]} bus driven"
                if not bad:
                    self.r("PASS", f"{SLOTS[s]} {kind}: all patterns ok")
                for (bs, ch), e in sorted(bad.items()):
                    stuck = {got for _, got in e}
                    what = f"stuck at {stuck.pop()}" if len(stuck) == 1 and len(e) == 1 else "pattern errors (short/crosstalk?)"
                    self.r("FAIL", f"{SLOTS[bs]}.{ch + 1} ({SLOT_LINES[bs][ch]}) {kind}: {what}")

        for s in sorted({c[0] for c in released}):
            chans = [c for c in released if c[0] == s]
            follows = 0
            for v in (1, 0, 1, 0):
                self.drive({c: v for c in chans})
                time.sleep(0.002)
                rd = self.sample()
                follows += all(rd(*c) == v for c in chans)
            self.drive({})
            if follows == 4:
                self.r("FAIL", f"{SLOTS[s]}: {SLOT_BUS[s]} bus is 'in' but the pins follow the FPGA output: "
                               f"FPGA drives against the SCU4.1 level shifters")
            else:
                self.r("PASS", f"{SLOTS[s]}: {SLOT_BUS[s]} bus is 'in', FPGA releases the pins")

    # ---- 5
    def test_links(self, links, cycles):
        Report.section("5  external links output -> input")
        if not links:
            self.r("SKIP", "no --link given")
            return
        for (os_, och), (is_, ich) in links:
            name = f"{SLOTS[os_]}.{och + 1} ({SLOT_LINES[os_][och]}) -> {SLOTS[is_]}.{ich + 1} ({SLOT_LINES[is_][ich]})"
            if self.kinds[os_] != "out" or self.kinds[is_] != "in":
                self.r("SKIP", f"{name}: needs an output cardlet in {SLOTS[os_]} and an input cardlet in {SLOTS[is_]}")
                continue
            if not self.bus_out(os_):
                self.r("SKIP", f"{name}: {SLOT_BUS[os_]} bus is 'in', the output cannot drive")
                continue
            if SLOT_BUS[is_] == "BS" or self.bus_out(is_):
                self.r("SKIP", f"{name}: {SLOT_BUS[is_]} bus is 'out', the input cannot reach the FPGA")
                continue
            seen = []
            for i in range(cycles):
                for v in (1, 0):
                    self.drive({(os_, och): v})
                    time.sleep(0.005)
                    seen.append((v, self.sample()(is_, ich)))
            self.drive({})
            if all(v == got for v, got in seen):
                self.r("PASS", f"{name}: follows ({cycles} cycles)")
            elif all(v != got for v, got in seen):
                self.r("PASS", f"{name}: follows inverted ({cycles} cycles)")
            else:
                got = {g for _, g in seen}
                self.r("FAIL", f"{name}: " + (f"input stuck at {got.pop()}" if len(got) == 1 else "input does not follow"))

    # ---- 6
    def test_lemo(self, links, cycles):
        Report.section("6  front LEMO output -> input (external cable)")
        for out, inp in links:
            o, i = (LEMO_SLOT, out), (LEMO_SLOT, NR_LEMO_OUT + inp)
            name = f"LEMO_OUT_{out} -> LEMO_IN_{inp}"
            idle = self.sample()(*i)
            seen = []
            for _ in range(cycles):
                for v in (1, 0):
                    self.drive({o: v})
                    time.sleep(0.005)
                    rd = self.sample()
                    seen.append((v, rd(*i), rd(*o)))
            self.drive({})
            if not all(v == fb for v, _, fb in seen):
                self.r("FAIL", f"{name}: LEMO_OUT_{out} feedback (front_in = front_out) does not follow")
            elif all(v == got for v, got, _ in seen):
                self.r("PASS", f"{name}: follows ({cycles} cycles)")
            elif all(v != got for v, got, _ in seen):
                self.r("PASS", f"{name}: follows inverted ({cycles} cycles)")
            else:
                got = {g for _, g, _ in seen}
                if len(got) == 1:
                    self.r("FAIL", f"{name}: input stuck at {got.pop()} (idle {idle}). Cable? Gateware before "
                                   f"35aa7d4ec drives the LEMO outputs from the SCU GPIO, not from the blackbox")
                else:
                    self.r("FAIL", f"{name}: input does not follow")

    # ---- extra modes
    def watch(self, interval):
        ins = [(s, ch) for s in range(6) if self.kinds[s] in ("in", "mixed") for ch in range(6)]
        if not ins:
            print("no input cardlet inserted")
            return
        print("inputs: " + " ".join(f"{SLOTS[s]}.{ch + 1}" for s, ch in ins) + "   (Ctrl-C to stop)")
        try:
            while True:
                rd = self.sample()
                print("        " + " ".join(f"{rd(*c):>4}" for c in ins), flush=True)
                time.sleep(interval)
        except KeyboardInterrupt:
            print()

    def toggle(self, targets, hz, seconds):
        chans = []
        for s, ch in targets:
            chans += [(s, c) for c in range(6)] if ch is None else [(s, ch)]
        chans = [c for c in chans if self.kinds[c[0]] == "out"]
        if not chans:
            print("nothing to toggle (no output cardlet in the given slots)")
            return
        print(f"toggling {' '.join(f'{SLOTS[s]}.{c + 1}' for s, c in chans)} at {hz} Hz for {seconds} s")
        end = time.time() + seconds
        v = 1
        while time.time() < end:
            self.drive({c: v for c in chans})
            v ^= 1
            time.sleep(0.5 / hz)
        self.drive({})


# ---------------------------------------------------------------- main

def parse_chan(text, allow_slot=False):
    name, _, ch = text.strip().upper().partition(".")
    if name not in SLOTS:
        raise argparse.ArgumentTypeError(f"bad slot '{name}', use one of {','.join(SLOTS)}")
    if not ch:
        if allow_slot:
            return SLOTS.index(name), None
        raise argparse.ArgumentTypeError(f"'{text}': channel missing, e.g. {name}.1")
    if not ch.isdigit() or not 1 <= int(ch) <= 6:
        raise argparse.ArgumentTypeError(f"'{text}': channel must be 1..6")
    return SLOTS.index(name), int(ch) - 1


def parse_lemo(text):
    a, sep, b = text.partition("=")
    if not (sep and a.strip().isdigit() and b.strip().isdigit()):
        raise argparse.ArgumentTypeError("lemo format is OUT=IN, e.g. 0=0 (LEMO_OUT_0 -> LEMO_IN_0)")
    o, i = int(a), int(b)
    if not (0 <= o < NR_LEMO_OUT and 0 <= i < NR_LEMO_IN):
        raise argparse.ArgumentTypeError(f"'{text}': LEMO out must be 0..{NR_LEMO_OUT - 1}, in 0..{NR_LEMO_IN - 1}")
    return o, i


def parse_link(text):
    a, sep, b = text.partition("=")
    if not sep:
        raise argparse.ArgumentTypeError("link format is OUT=IN, e.g. L3.1=R1.1")
    return parse_chan(a), parse_chan(b)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("device", nargs="?", default="dev/wbm0", help="etherbone device (default dev/wbm0)")
    ap.add_argument("--cli", action="store_true", help="use eb-find/eb-read/eb-write instead of ebPy")
    ap.add_argument("--scub-base", type=lambda x: int(x, 0), help="SCU bus master base address (skip eb-find)")
    ap.add_argument("--drive", action="store_true", help="switch to gpio user plugin and drive outputs (tests 4, 5)")
    ap.add_argument("--link", type=parse_link, action="append", default=[], metavar="OUT=IN",
                    help="external cable from output channel to input channel, e.g. L3.1=R1.1 (repeatable)")
    ap.add_argument("--lemo", type=parse_lemo, action="append", default=[], metavar="OUT=IN",
                    help="cable from front LEMO output 0..3 to LEMO input 0..1, e.g. 0=0 (test 6, repeatable)")
    ap.add_argument("--cycles", type=int, default=10, help="toggle cycles per link (default 10)")
    ap.add_argument("--watch", action="store_true", help="with gpio plugin: print input cardlet values continuously")
    ap.add_argument("--toggle", type=lambda x: parse_chan(x, True), action="append", default=[], metavar="SLOT[.CH]",
                    help="with gpio plugin: toggle output channels for a scope/LED check")
    ap.add_argument("--hz", type=float, default=1.0, help="toggle frequency (default 1)")
    ap.add_argument("--seconds", type=float, default=10.0, help="toggle duration (default 10)")
    ap.add_argument("--settle", type=float, default=2.0, help="seconds to wait for stable cardlet IDs (default 2)")
    ap.add_argument("--yes", action="store_true", help="do not ask before driving outputs")
    ap.add_argument("--sim", metavar="SPEC", help="offline: simulated hardware, e.g. L2=out,L3=out,R1=in[,nocomm][,contention]")
    args = ap.parse_args()

    table = load_cardlet_table()
    try:
        if args.sim is not None:
            comm = SimComm(args.sim, args.link, table, args.lemo)
        elif args.cli:
            comm = CliComm(args.device, BB_SLOT, args.scub_base)
        else:
            comm = EbPyComm(args.device, BB_SLOT)
    except ImportError:
        sys.exit("ebPy module 'eb' not found: use --cli (eb-tools) or set PYTHONPATH")
    except CommError as e:
        sys.exit(f"connect: {e}")

    report = Report()
    t = BackplaneTest(comm, report, table)
    uses_gpio = args.drive or args.watch or args.toggle or args.lemo
    try:
        t.test_identity()
        if t.test_blackbox() and t.test_backplane(args.settle) and uses_gpio:
            if not args.yes and args.sim is None:
                ans = input("\nThis switches the blackbox to the gpio user plugin and drives the cardlet"
                            + (" and front LEMO" if args.lemo else "") + " outputs.\n"
                            "Connected equipment will see the signals. Continue? [y/N] ")
                if ans.strip().lower() != "y":
                    uses_gpio = False
            if uses_gpio:
                t.gpio_setup(lemo=bool(args.lemo))
                if args.drive:
                    t.test_loopback()
                    t.test_links(args.link, args.cycles)
                if args.lemo:
                    t.test_lemo(args.lemo, args.cycles)
                if args.toggle:
                    t.toggle(args.toggle, args.hz, args.seconds)
                if args.watch:
                    t.watch(0.5)
    except CommError as e:
        report("FAIL", f"communication: {e}")
    except KeyboardInterrupt:
        print("\ninterrupted")
    finally:
        try:
            t.gpio_restore()
        except CommError as e:
            report("FAIL", f"restore: {e}")

    c = report.counts
    print(f"\nresult: {c['PASS']} pass, {c['FAIL']} fail, {c['WARN']} warn, {c['SKIP']} skip")
    sys.exit(1 if c["FAIL"] else 0)


if __name__ == "__main__":
    main()
