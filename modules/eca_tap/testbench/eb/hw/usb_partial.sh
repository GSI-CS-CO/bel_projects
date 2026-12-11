#!/usr/bin/env bash
# First hardware test of the ECA tap over USB (or any Etherbone device): partial-message framing and the
# max reset value. Same traffic as the simulated eb_tools test (test_eca_eb.py), so results compare 1:1.
#
# usage: ./usb_partial.sh [device]        default device: dev/ttyUSB0 (any Etherbone device, e.g. udp/<ip>)
# Tools: EB_TOOLS, default ../test/build/tools/bin (make -C ../test tools, see ../tools/build_tools.sh).
# The board needs no WR lock: deadlines are taken from the board's own time (eb-mon -v, Current TAI).
# No ECA rules are needed; the ECA discards events without matching conditions.
#
# Expected, patched gateware (sim result 2026-11-12):
#   part A: # of messages 7 (3 + 2 + 2); the 5-word partial, the 8 single-word cycles and the eb-write word
#           are ignored; min/max ~ +1 s minus USB latency; # of dropped msgs 0
#   part B: only late messages (deadline 1 s in the past): max ~ -1 s, NOT -1 (old max reset flaw)
# Expected, unpatched gateware: part A 8 messages (single-word cycles counted as one) and a garbage max,
#   "# of dropped msgs : n/a"; part B max stays -1.
set -uo pipefail
DEV=${1:-dev/ttyUSB0}
T=${EB_TOOLS:-$(cd "$(dirname "$0")" && pwd)/../test/build/tools/bin}
[ -x "$T/eb-mon" ] && [ -x "$T/eb-inject" ] || { echo "no tools in $T: run make -C ../test tools" >&2; exit 2; }
LOG=$(dirname "$0")/usb_partial_$(date +%Y%m%d_%H%M%S).log
exec > >(tee "$LOG") 2>&1

run() { echo "\$ $*"; "$@"; local rc=$?; [ $rc -eq 0 ] || echo "!! rc=$rc"; return $rc; }
# board time in ns. eb-mon -d is broken upstream (no 'case d' in its getopt switch -> "bad getopt result"),
# so take the "Current TAI: ... , <N> us" line of eb-mon -v
now_ns() {
  local us
  us=$("$T/eb-mon" -v "$DEV" | sed -n 's/^Current TAI:.*, \([0-9]\+\) us$/\1/p' | head -1)
  [ -n "$us" ] && [ "$us" -gt 1000000 ] || { echo "cannot read board time with eb-mon -v" >&2; exit 1; }
  echo $(( us * 1000 ))
}

echo "== device $DEV, $(date)"
run "$T/eb-ls" "$DEV" || { echo "eb-ls failed (device present? dialout group?)"; exit 1; }
ECA_IN=0x$("$T/eb-ls" "$DEV" | awk '/ECA_UNIT:EVENTS_IN/ {print $(NF-1); exit}')
"$T/eb-ls" "$DEV" | grep -q "ECA-Tap" || { echo "no ECA-Tap in gateware"; exit 1; }
echo "== ECA event input at $ECA_IN"
NOW=$(now_ns) || exit 1; echo "== board time $NOW ns"

echo; echo "== part A: framing (partial / single-word messages)"
run "$T/eb-mon" "$DEV" ecatapreset 0
run "$T/eb-mon" "$DEV" ecatapenable
NOW=$(now_ns) || exit 1; DL=$(( NOW + 1000000000 ))
run "$T/eb-inject" -a "$ECA_IN" -n 3        "$DEV" 0x1234567800000001 $DL   # 3 correct messages
run "$T/eb-inject" -a "$ECA_IN" -n 2 -m one "$DEV" 0x1234567800000002 $DL   # 2 in one cycle
run "$T/eb-inject" -a "$ECA_IN" -w 5        "$DEV" 0x1234567800000003 $DL   # partial (5 words)
run "$T/eb-inject" -a "$ECA_IN" -w 1 -n 8   "$DEV" 0x1234567800000004 $DL   # 8 single-word cycles
run "$T/eb-write" "$DEV" "$ECA_IN/4" 0xdeadbeef                              # one word, as eb-write does
run "$T/eb-inject" -a "$ECA_IN" -n 2        "$DEV" 0x1234567800000005 $DL   # clean again
run "$T/eb-mon" "$DEV" -k
echo "-- expect patched: # of messages 7, min/max ~ +1e9 minus latency, dropped 0, partial 10 (5-word partial, 8 single words, eb-write word)"

echo; echo "== part B: max reset with only late messages"
run "$T/eb-mon" "$DEV" ecatapreset 0
run "$T/eb-mon" "$DEV" ecatapenable
NOW=$(now_ns) || exit 1; DL=$(( NOW - 1000000000 ))
run "$T/eb-inject" -a "$ECA_IN" -n 3 "$DEV" 0x1234567800000006 $DL   # absolute, > 0
run "$T/eb-mon" "$DEV" -k
echo "-- expect patched: # of messages 3, # of late messages 3, max ~ -1e9 (unpatched: max -1), partial 0"

echo; echo "== part C: partial and full message in one Etherbone cycle (one frame)"
run "$T/eb-mon" "$DEV" ecatapreset 0
run "$T/eb-mon" "$DEV" ecatapenable
NOW=$(now_ns) || exit 1; DL=$(( NOW + 1000000000 ))
run "$T/eb-inject" -a "$ECA_IN" -p 5,8 "$DEV" 0x1234567800000007 $DL      # 5-word partial + full message
run "$T/eb-inject" -a "$ECA_IN" -n 2   "$DEV" 0x1234567800000008 $DL      # clean messages afterwards
run "$T/eb-mon" "$DEV" -k
echo "-- expect patched: # of messages 3, partial 1, dropped 0. The mixed message takes event-ID low word"
echo "   and param high word of the full message as its deadline (7 << 32 ns = 30.06 s), exactly as the ECA"
echo "   does, so min or max shows 30.06 s minus the board time; the 2 clean messages after it are framed correctly."

echo; echo "== log: $LOG"
