"""wr_eca control: register map, table compiler (Python port of saftlib ECA::compile()) and a small driver
that programs the search and walker tables through the ECA's control port.

Taken unchanged from the eca_full measurement setup (not part of this repository), which needs the same
ECA programming.
"""

MASK64 = (1 << 64) - 1


# eca_auto_pkg.vhd register map
ECA_CHANNELS_GET = 0x00
ECA_SEARCH_CAPACITY_GET = 0x04
ECA_WALKER_CAPACITY_GET = 0x08
ECA_LATENCY_GET = 0x0C
ECA_FLIP_ACTIVE_OWR = 0x14
ECA_SEARCH_SELECT_RW = 0x20
ECA_SEARCH_RW_FIRST_RW = 0x24
ECA_SEARCH_RW_EVENT_HI_RW = 0x28
ECA_SEARCH_RW_EVENT_LO_RW = 0x2C
ECA_SEARCH_WRITE_OWR = 0x30
ECA_WALKER_SELECT_RW = 0x40
ECA_WALKER_RW_NEXT_RW = 0x44
ECA_WALKER_RW_OFFSET_HI_RW = 0x48
ECA_WALKER_RW_OFFSET_LO_RW = 0x4C
ECA_WALKER_RW_TAG_RW = 0x50
ECA_WALKER_RW_FLAGS_RW = 0x54
ECA_WALKER_RW_CHANNEL_RW = 0x58
ECA_WALKER_RW_NUM_RW = 0x5C
ECA_WALKER_WRITE_OWR = 0x60



# --- table compiler, ported from saftlib ECA::compile() -----------------------------------------------

def compile_tables(conditions, search_size):
    """conditions: list of dicts with id, mask, offset, tag, flags, channel, num.
    Returns (search, walk): search = [(event, first)], walk = [dict(next, offset, tag, flags, channel, num)]."""
    id_space = []
    for c in conditions:
        key = c["id"] & c["mask"]
        subkey = (c["id"] | (~c["mask"] & MASK64)) & MASK64
        rec = dict(c, key=key, open=True)
        id_space.append(rec)
        if subkey != MASK64:
            id_space.append(dict(c, key=subkey + 1, open=False))
    # at equal keys, closes are popped before opens are pushed
    # saftlib operator<: by key; closes before opens; opens with the largest subkey first, closes smallest first
    id_space.sort(key=lambda r: (r["key"], r["open"],
                                 -((r["id"] | (~r["mask"] & MASK64)) & MASK64) if r["open"]
                                 else (r["id"] & r["mask"])))

    search, walk, nxt = [], [], -1
    if not id_space or id_space[0]["key"] != 0:
        search.append((0, nxt))
    i = 0
    while i < len(id_space):
        cursor = id_space[i]["key"]
        while i < len(id_space) and id_space[i]["key"] == cursor and not id_space[i]["open"]:
            assert nxt != -1, "mismatched open/close"
            nxt = walk[nxt]["next"]
            i += 1
        while i < len(id_space) and id_space[i]["key"] == cursor and id_space[i]["open"]:
            r = id_space[i]
            walk.append(dict(next=nxt, offset=r["offset"], tag=r["tag"], flags=r["flags"],
                             channel=r["channel"], num=r["num"]))
            nxt = len(walk) - 1
            i += 1
        search.append((cursor, nxt))
    assert len(search) <= search_size, "too many conditions"
    search += [search[-1]] * (search_size - len(search))   # duplicate the last entry, as saftlib does
    return search, walk


class Eca:
    def __init__(self, ctrl):
        self.ctrl = ctrl

    async def info(self):
        c = self.ctrl
        return {"channels": await c.read(ECA_CHANNELS_GET),
                "search_capacity": await c.read(ECA_SEARCH_CAPACITY_GET),
                "walker_capacity": await c.read(ECA_WALKER_CAPACITY_GET),
                "latency": await c.read(ECA_LATENCY_GET)}

    async def program(self, conditions, search_size):
        search, walk = compile_tables(conditions, search_size)
        c = self.ctrl
        for i, (event, first) in enumerate(search):
            await c.write(ECA_SEARCH_SELECT_RW, i)
            await c.write(ECA_SEARCH_RW_FIRST_RW, first & 0xFFFF)
            await c.write(ECA_SEARCH_RW_EVENT_HI_RW, event >> 32)
            await c.write(ECA_SEARCH_RW_EVENT_LO_RW, event & 0xFFFFFFFF)
            await c.write(ECA_SEARCH_WRITE_OWR, 1)
        for i, w in enumerate(walk):
            await c.write(ECA_WALKER_SELECT_RW, i)
            await c.write(ECA_WALKER_RW_NEXT_RW, w["next"] & 0xFFFF)
            await c.write(ECA_WALKER_RW_OFFSET_HI_RW, (w["offset"] >> 32) & 0xFFFFFFFF)
            await c.write(ECA_WALKER_RW_OFFSET_LO_RW, w["offset"] & 0xFFFFFFFF)
            await c.write(ECA_WALKER_RW_TAG_RW, w["tag"])
            await c.write(ECA_WALKER_RW_FLAGS_RW, w["flags"])
            await c.write(ECA_WALKER_RW_CHANNEL_RW, w["channel"])
            await c.write(ECA_WALKER_RW_NUM_RW, w["num"])
            await c.write(ECA_WALKER_WRITE_OWR, 1)
        await c.write(ECA_FLIP_ACTIVE_OWR, 1)
        return search, walk


