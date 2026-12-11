#!/usr/bin/env python3
"""Make hardware-like simulation copies of two wr_eca files (wr-cores stays untouched).

usage: hwinit.py <wr_eca dir> <out dir>

- eca_search.vhd: pipeline registers r0_..r3_ start at '0', as Altera registers do at power-up
  (in plain simulation r*_known start as 'U').
- eca_sdp.vhd: RAM contents start at '0' (Altera RAM init), and a read of the address that is written
  in the same clock returns the old data instead of 'X'. On hardware (MLAB, no_rw_check) it returns old or
  new data; either way the reader gets a word it should not have. 'X' would stop the simulation inside the
  ECA instead of showing what the corrupted message does.
"""
import re
import sys

src, out = sys.argv[1], sys.argv[2]
s = open(f"{src}/eca_search.vhd").read()
s, n = re.subn(r"^  signal (r[0-3]_\w+)\s*:\s*(\w+)\s*;",
               lambda m: f"  signal {m.group(1)} : {m.group(2)} := "
                         f"{chr(39) + '0' + chr(39) if m.group(2) == 'std_logic' else '(others => ' + chr(39) + '0' + chr(39) + ')'};"
                         " -- HWINIT: power-up 0", s, flags=re.M)
assert n > 20, n
open(f"{out}/eca_search.vhd", "w").write(s)

t = open(f"{src}/eca_sdp.vhd").read()
for old, new in (("(others => (others => '-'));", "(others => (others => '0')); -- HWINIT: RAM init 0"),
                 ("r_data_o <= f_eca_mux(r_bypass, c_undef, r_data);",
                  "r_data_o <= r_data; -- HWINIT: read-during-write returns old data (hardware: old or new)")):
    assert t.count(old) == 1, old
    t = t.replace(old, new)
open(f"{out}/eca_sdp.vhd", "w").write(t)
