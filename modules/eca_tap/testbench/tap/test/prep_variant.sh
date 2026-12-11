#!/usr/bin/env bash
# Build the eca_tap sources for one variant, independent of the working tree state.
# usage: prep_variant.sh <variant> <out dir> [bel_projects dir]
#
# Variants are the commits that introduced each fix, found by their subject line in the history of HEAD,
# so they keep working after a rebase or merge:
#   orig     the parent of the framing commit (unpatched tap)
#   framing  "eca_tap: fixes for misalignment after partial tmsg ..."
#   time     "eca_tap: keep the time sample fresh ..."
#   counters "eca_tap: add drop and partial counters ..."
#   wt       the working tree (default in the Makefiles, for development)
# A variant can be pinned to any commit with REF_<variant>=<git ref>, e.g. REF_orig=master.
#
# Files are only rewritten when their content changes, so make does not rebuild without need.
set -euo pipefail
V=$1; OUT=$(realpath -m "$2"); BEL=$(realpath "${3:-$(git rev-parse --show-toplevel)}")
FILES="modules/eca_tap/eca_tap.vhd modules/eca_tap/eca_tap_auto.vhd modules/eca_tap/eca_tap_auto_pkg.vhd
modules/eca_tap/eca_tap_auto.py modules/eca_tap/eca_tap_regs.h modules/eca_tap/eca_tap.xml"
G="git -c safe.directory=* -C $BEL"

subject() {
  case $1 in
    framing)  echo '^eca_tap: fixes for misalignment after partial tmsg' ;;
    time)     echo '^eca_tap: keep the time sample fresh' ;;
    counters) echo '^eca_tap: add drop and partial counters' ;;
    *) echo "unknown variant $1" >&2; exit 2 ;;
  esac
}

find_ref() {
  local pin="REF_$1"
  if [ -n "${!pin:-}" ]; then echo "${!pin}"; return; fi
  if [ "$1" = orig ]; then echo "$(find_ref framing)^"; return; fi
  local c; c=$($G log -1 --format=%H --grep="$(subject "$1")" HEAD)
  [ -n "$c" ] || { echo "variant $1: no commit matching '$(subject "$1")' in the history of HEAD" >&2; exit 2; }
  echo "$c"
}

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
if [ "$V" = wt ]; then
  for f in $FILES; do mkdir -p "$TMP/$(dirname "$f")"; cp "$BEL/$f" "$TMP/$f"; done
  DESC="working tree"
else
  REF=$(find_ref "$V")
  for f in $FILES; do mkdir -p "$TMP/$(dirname "$f")"; $G show "$REF:$f" > "$TMP/$f"; done
  DESC="$($G log -1 --format='%h %s' "$REF")"
fi

changed=0
for f in $FILES; do
  if ! cmp -s "$TMP/$f" "$OUT/$f" 2>/dev/null; then
    mkdir -p "$OUT/$(dirname "$f")"; cp "$TMP/$f" "$OUT/$f"; changed=1
  fi
done
[ $changed = 0 ] || echo "$V: sources from $DESC -> $OUT"
[ -e "$OUT/.stamp" ] && [ $changed = 0 ] || touch "$OUT/.stamp"
