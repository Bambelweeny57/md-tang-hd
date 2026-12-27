#!/bin/sh
# Build a design for the Tang Nano 20K with the open-source flow (OSS CAD Suite).
#
#   tools/build.sh blinky          # writes build/blinky.fs
#   tools/build.sh blinky --load   # build, then load into the FPGA's SRAM
#
# --load lasts until power-off and leaves the board's flash alone (tools/load.py).
#
# DEFINES="-DMHZ=54" VARIANT=54 tools/build.sh sdram: a variant, as build/sdram-54.fs
#
# SEED=2: another placement.
#
# Needs OSS CAD Suite in D:/Github/Tools/oss-cad-suite (or set OSS_CAD), and
# PlatformIO's Python (or set PYTHON) for loading.
set -e

design=$1
[ -n "$design" ] || { echo "usage: $0 <design> [--load]"; exit 1; }

root=$(cd "$(dirname "$0")/.." && pwd)
# The tools are Windows programs: give them D:/... paths, not Git Bash /d/...
command -v cygpath >/dev/null && root=$(cygpath -m "$root")
src="$root/fpga/$design"
out="$root/build"
[ -d "$src" ] || { echo "no design at fpga/$design"; exit 1; }

PYTHON=${PYTHON:-$HOME/.platformio/penv/Scripts/python.exe}
OSS_CAD=${OSS_CAD:-/d/Github/Tools/oss-cad-suite}
export PYTHONWARNINGS=ignore

mkdir -p "$out"
cd "$src"
name=$design${VARIANT:+-$VARIANT}
common="$root/fpga/common"
sources="$(ls *.v | tr '\n' ' ') $(ls "$common"/*.v | grep -v '/font\.v$' | tr '\n' ' ')"

# A file "uses" names other folders of fpga/ that the design needs
for d in $(cat uses 2>/dev/null); do sources="$sources $(ls "$root/fpga/$d"/*.v | tr '\n' ' ')"; done

# The suite's own Python must not see these paths, nor ours the suite's
suite() { PATH="$OSS_CAD/bin:$OSS_CAD/lib:$PATH" "$@"; }

echo "== yosys: synthesis"
suite yosys -q -l "$out/$name-yosys.log" \
    -p "read_verilog $DEFINES -I. -I$common $sources; synth_gowin -family gw2a -top top -json $out/$name.json"

echo "== nextpnr: place and route"
suite nextpnr-himbaechel -q -l "$out/$name-pnr.log" \
    --json "$out/$name.json" --write "$out/$name-pnr.json" \
    ${SEED:+--seed $SEED} --device GW2AR-LV18QN88C8/I7 --vopt family=GW2A-18C --vopt cst="$design.cst"
grep -E "Max frequency for clock|Info: +(LUT4|DFF|ALU|BSRAM|OSER10|rPLL)" "$out/$name-pnr.log" | sed 's/^Info: */   /' || true

echo "== gowin_pack: bitstream"
suite gowin_pack -d GW2A-18C -o "$out/$name.fs" "$out/$name-pnr.json"
echo "   $out/$name.fs"

if [ "$2" = "--load" ]; then
    echo "== loading into SRAM (not flash)"
    "$PYTHON" "$root/tools/load.py" "$out/$name.fs"
fi
