#!/bin/sh
# Simulates fpga/hdmi in both modes, side by side, and checks the signal with
# fpga/hdmi/sim/decode.py. A whole frame of each.
cd "$(dirname "$0")/.." && mkdir -p build
PYTHON=${PYTHON:-$HOME/.platformio/penv/Scripts/python.exe}
OSS_CAD=${OSS_CAD:-/d/Github/Tools/oss-cad-suite}
suite() { PATH="$OSS_CAD/bin:$OSS_CAD/lib:$PATH" "$@"; }
suite iverilog -g2012 -Ifpga/common -o build/hdmi_tb.vvp fpga/hdmi/sim/tb.v \
    fpga/hdmi/pattern.v fpga/common/hdmi_tx.v fpga/common/tmds_encoder.v || exit 1
mode() {
    suite vvp -n build/hdmi_tb.vvp +md=$1 +out=build/sym$1.txt > build/vvp$1.txt &&
    "$PYTHON" fpga/hdmi/sim/decode.py build/sym$1.txt $2 $3
}
mode 1 860 524 & a=$!
mode 0 858 525 & b=$!
wait $a; ra=$?
wait $b; rb=$?
[ $ra = 0 ] && [ $rb = 0 ]
