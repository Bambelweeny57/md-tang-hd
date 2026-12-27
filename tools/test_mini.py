"""Simulate fpga/mini for some frames: its serial output, and build/mini.png"""
import os
import struct
import subprocess
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FPGA, OUT = ROOT / "fpga", ROOT / "build" / "mini_sim"
ZIG = os.environ.get("ZIG", "D:/Github/Tools/zig/ziglang/zig.exe")
OSS = Path(os.environ.get("OSS_CAD_WIN", "D:/Github/Tools/oss-cad-suite"))
OUT.mkdir(parents=True, exist_ok=True)
for name in ("fpga/mini/rom.hex", "fpga/m68k/ucode.hex"): (OUT / Path(name).name).write_bytes((ROOT / name).read_bytes())
env = dict(os.environ, PATH=f"{OSS / 'bin'};{OSS / 'lib'};{os.environ['PATH']}", VERILATOR_ROOT=str(OSS / "share/verilator"))
subprocess.run([OSS / "bin/verilator_bin.exe", "--cc", "-O3", "--public-flat-rw", "-Wno-fatal", "-Wno-lint", "--Mdir", OUT, f"-I{FPGA / 'm68k'}",
                "--top-module", "mini", FPGA / "mini/mini.v", FPGA / "vdp/vdp.v", FPGA / "vdp/vdp_draw.v", FPGA / "m68k/m68k.v",
                FPGA / "m68k/m68k_decode.v", FPGA / "common/uart_tx.v"], env=env, check=True, stdout=subprocess.DEVNULL)
inc = OSS / "share/verilator/include"
subprocess.run([ZIG, "c++", "-std=c++17", "-O2", "-w", "-fno-sanitize=all", "-DVERILATOR=1",
                *[f"-DVM_{x}=0" for x in ("COVERAGE", "SC", "TRACE", "TRACE_FST", "TRACE_VCD", "TRACE_SAIF")], "-I", OUT, "-I", inc,
                "-I", inc / "vltstd", "-o", OUT / "test.exe", *OUT.glob("Vmini*.cpp"), inc / "verilated.cpp",
                inc / "verilated_threads.cpp", FPGA / "mini/sim/test.cpp"], check=True)
done = subprocess.run([OUT / "test.exe", sys.argv[1] if len(sys.argv) > 1 else "33", "mini.ppm"], cwd=OUT, capture_output=True)
print(done.stdout.decode().replace("\r", ""), end="")
data = (OUT / "mini.ppm").read_bytes()[len(b"P6 320 224 255\n"):]
raw = b"".join(b"\0" + data[960 * y:960 * y + 960] for y in range(224))
chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
(ROOT / "build/mini.png").write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 320, 224, 8, 2, 0, 0, 0))
                                      + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
sys.exit(done.returncode)
