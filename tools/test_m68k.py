"""Test the Verilog 68000 with SingleStepTests' files, several at once.

  python tools/test_m68k.py [name ...]      e.g. ADD.w MOVE.l; without a name all of them

SHOW=5 shows more of what goes wrong, ERRORS=1 also the address errors.
The files are the ones md-touch4 fetched (or set M68K_TESTS).
"""
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC, OUT = ROOT / "fpga" / "m68k", ROOT / "build" / "m68k_sim"
DATA = Path(os.environ.get("M68K_TESTS", ROOT.parent / "md-touch4/test/m68k/data/v1"))
ZIG = os.environ.get("ZIG", "D:/Github/Tools/zig/ziglang/zig.exe")
OSS = Path(os.environ.get("OSS_CAD_WIN", "D:/Github/Tools/oss-cad-suite"))
JOBS = max(1, (os.cpu_count() or 2) - 2)

OUT.mkdir(parents=True, exist_ok=True)
subprocess.run([sys.executable, ROOT / "tools/m68k_ucode.py"], check=True)
env = dict(os.environ, PATH=f"{OSS / 'bin'};{OSS / 'lib'};{os.environ['PATH']}", VERILATOR_ROOT=str(OSS / "share/verilator"))
subprocess.run([OSS / "bin/verilator_bin.exe", "--cc", "-O3", "--public-flat-rw", "-Wno-fatal", "-Wno-lint", "--Mdir", OUT,
                "--top-module", "m68k", "m68k.v", "m68k_decode.v"], cwd=SRC, env=env, check=True)
inc = OSS / "share/verilator/include"
cpp = [f for f in OUT.glob("Vm68k*.cpp")] + [inc / "verilated.cpp", inc / "verilated_threads.cpp", SRC / "sim/test.cpp"]


def compile_one(f):
    o = OUT / (f.stem + ".o")
    if f.parent == inc and o.exists() and o.stat().st_mtime > f.stat().st_mtime: return o     # Verilator's own: once
    subprocess.run([ZIG, "c++", "-std=c++17", "-O2", "-w", "-fno-sanitize=all", "-DVERILATOR=1", "-DVM_COVERAGE=0", "-DVM_SC=0",
                    "-DVM_TRACE=0", "-DVM_TRACE_FST=0", "-DVM_TRACE_VCD=0", "-DVM_TRACE_SAIF=0", "-I", OUT, "-I", inc,
                    "-I", inc / "vltstd", "-c", f, "-o", o], check=True)
    return o


with ThreadPoolExecutor(JOBS) as pool:
    objects = list(pool.map(compile_one, cpp))
exe = OUT / "test.exe"
subprocess.run([ZIG, "c++", "-o", exe, *objects], check=True)

labels = dict(re.findall(r"U_(\w+) = 9'd(\d+)", (SRC / "ucode.vh").read_text()))
files = sorted((f for f in DATA.glob("*.bin") if not sys.argv[1:] or f.name.split(".json")[0] in sys.argv[1:]),
               key=lambda f: -f.stat().st_size)


def run(f):
    r = subprocess.run([exe, labels["FIN"], labels["STOPPED"], f.as_posix()], capture_output=True, text=True, cwd=SRC)
    return f.name, r.returncode, r.stdout + ("" if r.returncode in (0, 1) else f"{f.name}: crashed {r.returncode} {r.stderr[-300:]}\n")


began = time.time()
with ThreadPoolExecutor(JOBS) as pool:
    results = sorted(pool.map(run, files))
print("".join(text for _, code, text in results if code or len(files) < 6), end="")
alike = [tuple(map(int, re.findall(r"(\d+) address errors, +(\d+) not", t)[0])) for _, _, t in results if "address errors" in t]
print(f"{sum(c == 0 for _, c, _ in results)} of {len(results)} files pass; address errors: "
      f"{sum(a for a, _ in alike)}, not alike {sum(b for _, b in alike)}; {time.time() - began:.0f} s")
sys.exit(any(c for _, c, _ in results))
