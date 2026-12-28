#!/bin/sh
# Simulate fpga/console/loader.v
set -e
root=$(cd "$(dirname "$0")/.." && pwd); command -v cygpath >/dev/null && root=$(cygpath -m "$root")
OSS_CAD=${OSS_CAD:-/d/Github/Tools/oss-cad-suite}
PATH="$OSS_CAD/bin:$OSS_CAD/lib:$PATH"
iverilog -g2012 -o "$root/build/loader_tb.vvp" "$root/fpga/console/sim/loader_tb.v" "$root/fpga/console/loader.v" \
    "$root/fpga/common/uart_rx.v" "$root/fpga/common/uart_tx.v"
vvp "$root/build/loader_tb.vvp"
