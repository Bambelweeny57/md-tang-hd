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
for name in ("fpga/fm/fm_rom.hex", "fpga/mini/rom.hex", "fpga/m68k/ucode.hex", "fpga/z80/z80_ucode.hex"): (OUT / Path(name).name).write_bytes((ROOT / name).read_bytes())
env = dict(os.environ, PATH=f"{OSS / 'bin'};{OSS / 'lib'};{os.environ['PATH']}", VERILATOR_ROOT=str(OSS / "share/verilator"))
subprocess.run([OSS / "bin/verilator_bin.exe", "--cc", "-O3", "--public-flat-rw", "-Wno-fatal", "-Wno-lint", "--Mdir", OUT, f"-I{FPGA / 'm68k'}", f"-I{FPGA / 'z80'}",
                "--top-module", "mini", FPGA / "mini/mini.v", FPGA / "vdp/vdp.v", FPGA / "vdp/vdp_draw.v", FPGA / "fm/fm.v", FPGA / "z80/z80.v", FPGA / "z80/zbus.v", FPGA / "psg/psg.v", FPGA / "common/mix48.v", FPGA / "m68k/m68k.v",
                FPGA / "m68k/m68k_decode.v", FPGA / "common/uart_tx.v"], env=env, check=True, stdout=subprocess.DEVNULL)
inc = OSS / "share/verilator/include"
subprocess.run([ZIG, "c++", "-std=c++17", "-O2", "-w", "-fno-sanitize=all", "-DVERILATOR=1",
                *[f"-DVM_{x}=0" for x in ("COVERAGE", "SC", "TRACE", "TRACE_FST", "TRACE_VCD", "TRACE_SAIF")], "-I", OUT, "-I", inc,
                "-I", inc / "vltstd", "-o", OUT / "test.exe", *OUT.glob("Vmini*.cpp"), inc / "verilated.cpp",
                inc / "verilated_threads.cpp", FPGA / "mini/sim/test.cpp"], check=True)
frames = sys.argv[1] if len(sys.argv) > 1 else "33"
# Two at once, with resets of different lengths: all that is sent has to be the same
runs = [subprocess.Popen([OUT / "test.exe", frames, f"mini{n}.ppm", n], cwd=OUT, stdout=subprocess.PIPE) for n in ("100", "1237")]
text = [p.communicate()[0].decode().replace("\r", "") for p in runs]
print(text[0], end="")
bad = any(p.returncode for p in runs) or text[0] != text[1]
if text[0] != text[1]:
    a, b = next((x, y) for x, y in zip(text[0].split("\n"), text[1].split("\n")) if x != y)
    print(f"WRONG: a longer reset makes a difference: {a} / {b}")
data = (OUT / "mini100.ppm").read_bytes()[len(b"P6 320 224 255\n"):]
raw = b"".join(b"\0" + data[960 * y:960 * y + 960] for y in range(224))
chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
(ROOT / "build/mini.png").write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 320, 224, 8, 2, 0, 0, 0))
                                      + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
sys.exit(bad)
