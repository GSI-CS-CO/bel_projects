"""Etherbone over UDP/IPv4/Ethernet: frame builder and a WR fabric source driver.

Layouts follow ip_cores/etherbone-core/hdl/eb_slave_core/eb_hdr_pkg.vhd:
  EB header  (32 bit): magic 0x4E6F | ver(4)=1 | res | no_response | probe_res | probe | addr_size(4) | data_size(4)
  record hdr (32 bit): bca_cfg rca_cfg rd_fifo res drop_cyc wca_cfg wr_fifo res | sel(8) | wr_cnt(8) | rd_cnt(8)
  followed by the write base address and wr_cnt data words (then read base and read addresses, unused here)
Sizes are bit masks: 0x4 = 32 bit.
"""

import struct

from cocotb.triggers import RisingEdge

ECA_EVENT_ADDR = 0x7FFFFFF0
EB_PORT = 0xEBD0
WRF_DATA, WRF_STATUS = 0b00, 0b10


def eb_header(no_response=True):
    return (0x4E6F << 16) | (1 << 12) | (int(no_response) << 10) | (0x4 << 4) | 0x4


def eb_record(writes, base=ECA_EVENT_ADDR, wr_fifo=True, drop_cyc=True, sel=0xF):
    """One record writing `writes` (up to 255 words) to `base` (wr_fifo: all to the same address).
    drop_cyc: CYC falls after this record."""
    assert 0 < len(writes) <= 255
    hdr = (int(drop_cyc) << 27) | (int(wr_fifo) << 25) | (sel << 16) | (len(writes) << 8)
    return [hdr, base] + list(writes)


def _csum(data):
    s = sum(struct.unpack(f"!{len(data) // 2}H", data))
    while s >> 16:
        s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF


def eb_frame(records, no_response=True, src_mac=0x02_00_00_00_00_01, dst_mac=0x02_00_00_00_00_02,
             src_ip=0xC0A80001, dst_ip=0xC0A80002, src_port=0xEBD0, truncate_words=None):
    """Ethernet frame (bytes, no FCS) carrying one Etherbone packet with the given records (lists of words).
    truncate_words: cut the Etherbone payload after this many 32-bit words while the UDP/IP lengths still
    announce the full packet (models a frame cut short, e.g. by a faulty sender)."""
    words = [eb_header(no_response)] + [w for r in records for w in r]
    payload = b"".join(struct.pack("!I", w & 0xFFFFFFFF) for w in words)
    udp_len = 8 + len(payload)
    udp = struct.pack("!HHHH", src_port, EB_PORT, udp_len, 0)          # UDP checksum 0 = unused
    ip = struct.pack("!BBHHHBBHII", 0x45, 0, 20 + udp_len, 0, 0x4000, 64, 17, 0, src_ip, dst_ip)
    ip = ip[:10] + struct.pack("!H", _csum(ip)) + ip[12:]
    eth = dst_mac.to_bytes(6, "big") + src_mac.to_bytes(6, "big") + struct.pack("!H", 0x0800)
    if truncate_words is not None:
        payload = payload[:4 * truncate_words]
    frame = eth + ip + udp + payload
    if len(frame) < 60:
        frame += bytes(60 - len(frame))                               # Ethernet minimum, no FCS
    return frame


class FabricSource:
    """Drives the WR fabric sink of the wrapper (snk_*): one cycle per frame, a class-7 status word first
    (as the WR endpoint delivers frames for the Etherbone port), then 16-bit data words."""

    def __init__(self, dut):
        self.dut = dut
        for n in ("cyc", "stb", "adr", "sel", "dat"):
            getattr(dut, f"snk_{n}_i").value = 0
        self.frames = 0

    async def _word(self, adr, sel, dat):
        d = self.dut
        d.snk_stb_i.value = 1
        d.snk_adr_i.value = adr
        d.snk_sel_i.value = sel
        d.snk_dat_i.value = dat
        while True:
            await RisingEdge(d.clk_sys_i)
            if not int(d.snk_stall_o.value):
                break

    async def send(self, frame, gap=10):
        """gap: idle clk_sys after the frame (Ethernet: 12 bytes IFG + 8 preamble = 10 fabric words)."""
        d = self.dut
        d.snk_cyc_i.value = 1
        await self._word(WRF_STATUS, 0b11, 0x8000)
        if len(frame) % 2:
            frame += b"\x00"
        for i in range(0, len(frame), 2):
            await self._word(WRF_DATA, 0b11, (frame[i] << 8) | frame[i + 1])
        d.snk_stb_i.value = 0
        for _ in range(4):                       # let the last acks arrive
            await RisingEdge(d.clk_sys_i)
        d.snk_cyc_i.value = 0
        self.frames += 1
        for _ in range(gap):
            await RisingEdge(d.clk_sys_i)
