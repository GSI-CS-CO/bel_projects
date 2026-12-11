#!/usr/bin/env bash
# Build eb-mon (from this checkout's tools/, i.e. with the eca_tap changes) and eb-inject into <out dir>/bin,
# next to links to the stock Etherbone tools (eb-ls, eb-write, ...).
# usage: build_tools.sh <out dir> [bel_projects dir]
#
# libetherbone: an installed one is used if found (EB_PREFIX, else /opt/etherbone or /usr/local, wherever
# include/etherbone.h exists). Otherwise it is built from ip_cores/etherbone-core/api, which needs autotools;
# the source tree is copied, not touched.
set -euo pipefail
OUT=$(realpath -m "$1"); HERE=$(dirname "$(realpath "$0")")
BEL=$(realpath "${2:-$(git -C "$HERE" rev-parse --show-toplevel)}")
WRPC=$BEL/ip_cores/wrpc-sw
mkdir -p "$OUT/bin"

EBI=${EB_PREFIX:-}
if [ -z "$EBI" ]; then
  for p in /opt/etherbone /usr/local /usr; do [ -f "$p/include/etherbone.h" ] && { EBI=$p; break; }; done
fi
if [ -z "$EBI" ]; then
  echo "no installed libetherbone, building it from etherbone-core (needs autotools)"
  rm -rf "$OUT/eb-api"; cp -r "$BEL/ip_cores/etherbone-core/api" "$OUT/eb-api"
  (cd "$OUT/eb-api" && { make distclean >/dev/null 2>&1 || true; } && autoreconf -fi >/dev/null 2>&1 \
     && ./configure --prefix="$OUT/inst" >/dev/null && make -j"$(nproc)" >/dev/null && make install >/dev/null)
  EBI=$OUT/inst
fi
for t in "$EBI"/bin/eb-*; do [ -e "$t" ] && ln -sf "$t" "$OUT/bin/"; done

FLAGS="-Wall -O2 -I$EBI/include -L$EBI/lib -Wl,-rpath,$EBI/lib"
# eb-mon as tools/monitoring/Makefile builds it
gcc $FLAGS -I"$WRPC/include" -I"$WRPC/pp_printf" -DNOWB_SIMULATE -I"$BEL/tools" \
    "$BEL/tools/wb_api.c" "$WRPC/dev/w1.c" "$WRPC/dev/w1-temp.c" "$WRPC/dev/w1-eeprom.c" "$WRPC/tools/eb-w1.c" \
    -o "$OUT/bin/eb-mon" "$BEL/tools/monitoring/eb-mon.c" -letherbone -lm
gcc $FLAGS -o "$OUT/bin/eb-inject" "$HERE/eb-inject.c" -letherbone
echo "libetherbone from $EBI; tools in $OUT/bin: $(ls "$OUT/bin" | tr '\n' ' ')"
echo "eb-mon from $(git -c safe.directory='*' -C "$BEL" rev-parse --abbrev-ref HEAD) $(git -c safe.directory='*' -C "$BEL" rev-parse --short HEAD)$(git -c safe.directory='*' -C "$BEL" diff --quiet HEAD -- tools || echo ' + local changes')"
