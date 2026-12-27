"""Test the Verilog PSG against md-touch4's psg.c with random writes: six runs"""
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC, OUT = ROOT / "fpga/psg", ROOT / "build/psg_sim"
MD = Path(os.environ.get("MD_TOUCH4", ROOT.parent / "md-touch4")) / "components/megadrive"
ZIG = os.environ.get("ZIG", "D:/Github/Tools/zig/ziglang/zig.exe")
OSS = Path(os.environ.get("OSS_CAD_WIN", "D:/Github/Tools/oss-cad-suite"))
OUT.mkdir(parents=True, exist_ok=True)
env = dict(os.environ, PATH=f"{OSS / 'bin'};{OSS / 'lib'};{os.environ['PATH']}", VERILATOR_ROOT=str(OSS / "share/verilator"))
subprocess.run([OSS / "bin/verilator_bin.exe", "--cc", "-O3", "--public-flat-rw", "-Wno-fatal", "-Wno-lint", "--Mdir", OUT, "psg.v"],
               cwd=SRC, env=env, check=True, stdout=subprocess.DEVNULL)
model = (MD / "psg.c").read_text(encoding="utf-8")
old = "    if (p.volume[0] == 15 && p.volume[1] == 15 && p.volume[2] == 15 && p.volume[3] == 15 && p.dc == 0) return;\n"
assert model.count(old) == 1
(OUT / "model.c").write_text(model.replace(old, ""), encoding="utf-8")
inc = OSS / "share/verilator/include"
subprocess.run([ZIG, "cc", "-std=gnu2x", "-O2", "-fno-sanitize=all", "-I", MD, "-c", OUT / "model.c", "-o", OUT / "model.o"], check=True)
subprocess.run([ZIG, "c++", "-std=c++17", "-O2", "-w", "-fno-sanitize=all", "-DVERILATOR=1",
                *[f"-DVM_{x}=0" for x in ("COVERAGE", "SC", "TRACE", "TRACE_FST", "TRACE_VCD", "TRACE_SAIF")], "-I", OUT, "-I", inc,
                "-I", inc / "vltstd", "-I", MD, "-o", OUT / "test.exe", *OUT.glob("Vpsg*.cpp"), inc / "verilated.cpp",
                inc / "verilated_threads.cpp", SRC / "sim/test.cpp", OUT / "model.o"], check=True)
runs = [subprocess.Popen([OUT / "test.exe", str(i + 1)], stdout=subprocess.PIPE, text=True) for i in range(6)]
text = [r.communicate()[0] for r in runs]
print("".join(f"seed {i + 1}: {t}" for i, t in enumerate(text)), end="")
sys.exit(any(r.returncode for r in runs))
