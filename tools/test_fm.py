"""Test the Verilog YM2612 against md-touch4's fm.c, several runs at once.

  python tools/test_fm.py -r 6 [-s samples]            nonsense in the registers
  python tools/test_fm.py [-n games] [-f frames] [part of a name ...]
"""
import argparse
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = Path(os.environ.get("FM_SRC", ROOT / "fpga/fm"))      # another one, to see whether its faults are noticed
OUT = ROOT / "build" / os.environ.get("FM_OUT", "fm_sim")
TOUCH = Path(os.environ.get("MD_TOUCH4", ROOT.parent / "md-touch4"))
ZIG = os.environ.get("ZIG", "D:/Github/Tools/zig/ziglang/zig.exe")
OSS = Path(os.environ.get("OSS_CAD_WIN", "D:/Github/Tools/oss-cad-suite"))
JOBS = max(1, (os.cpu_count() or 2) - 2)
ap = argparse.ArgumentParser()
ap.add_argument("-r", type=int, default=0)
ap.add_argument("-s", type=int, default=40000)
ap.add_argument("-n", type=int, default=0)
ap.add_argument("-f", type=int, default=120)
ap.add_argument("names", nargs="*")
arg = ap.parse_args()

OUT.mkdir(parents=True, exist_ok=True)
(OUT / "fm_rom.hex").write_bytes((SRC / "fm_rom.hex").read_bytes())
env = dict(os.environ, PATH=f"{OSS / 'bin'};{OSS / 'lib'};{os.environ['PATH']}", VERILATOR_ROOT=str(OSS / "share/verilator"))
subprocess.run([OSS / "bin/verilator_bin.exe", "--cc", "-O3", "--public-flat-rw", "-Wno-fatal", "-Wno-lint", "--Mdir", OUT,
                "--top-module", "fm", "fm.v"], cwd=SRC, env=env, check=True, stdout=subprocess.DEVNULL)
inc, comp = OSS / "share/verilator/include", TOUCH / "components"

# The chip, and the Verilog, do not stop operators that nobody hears; md-touch4 does, to save time
model = (comp / "megadrive/fm.c").read_text(encoding="utf-8")
for old, new in (("on[c] = !silent(&f.ch[c]) && !(c == 5 && f.dac_on);", "on[c] = true;"),
                 ("const int32_t v = channel(c);", "const int32_t v = channel(c) & (c == 5 && f.dac_on ? 0 : -1);")):
    assert model.count(old) == 1, old
    model = model.replace(old, new)
model += "\nvoid c_fm_count(uint32_t n) { f.eg_count = n; }\n"
(OUT / "model.c").write_text(model, encoding="utf-8")
own = [*OUT.glob("Vfm*.cpp"), SRC / "sim/test.cpp", OUT / "model.c"]
fixed = [inc / "verilated.cpp", inc / "verilated_threads.cpp", *(f for f in (comp / "megadrive").glob("*.c") if f.name != "fm.c")]
RENAME = [f"-D{n}=c_{n}" for n in ("fm_init", "fm_reset", "fm_write", "fm_run")]


def compile_one(f):
    o = OUT / (f.stem + ".o")
    if f in fixed and o.exists() and o.stat().st_mtime > f.stat().st_mtime: return o
    dirs = [x for d in ("megadrive", "m68k", "z80") for x in ("-I", comp / d)]
    if f.suffix == ".c":
        cmd = [ZIG, "cc", "-std=gnu11", *(RENAME if f.name == "model.c" else [])]
    else:
        cmd = [ZIG, "c++", "-std=c++17", *[f"-DVM_{x}=0" for x in ("COVERAGE", "SC", "TRACE", "TRACE_FST", "TRACE_VCD", "TRACE_SAIF")],
               "-DVERILATOR=1", "-I", OUT, "-I", inc, "-I", inc / "vltstd"]
    subprocess.run([*cmd, "-O2", "-w", "-fno-sanitize=all", *dirs, "-c", f, "-o", o], check=True)
    return o


with ThreadPoolExecutor(JOBS) as pool: objects = list(pool.map(compile_one, own + fixed))
exe = OUT / "test.exe"
subprocess.run([ZIG, "c++", "-o", exe, *objects], check=True)

if arg.r: runs = [(f"seed {i + 1}", ["random", str(i + 1), str(arg.s)]) for i in range(arg.r)]
else:
    games = sorted(f for d in ("games", "roms") for f in (TOUCH / d).rglob("*") if f.suffix.lower() in (".bin", ".md", ".gen", ".smd"))
    if arg.names: games = [g for g in games if any(n.lower() in g.name.lower() for n in arg.names)]
    if arg.n and arg.n < len(games): games = [games[i * len(games) // arg.n] for i in range(arg.n)]
    runs = [(g.stem, [str(g), str(arg.f)]) for g in games]


def run(r):
    try:
        p = subprocess.run([exe, *r[1]], cwd=OUT, capture_output=True, text=True, timeout=600)
        return r[0], p.returncode, p.stdout or f"crashed {p.returncode}\n"
    except subprocess.TimeoutExpired:
        return r[0], 9, "took too long\n"


began = time.time()
with ThreadPoolExecutor(JOBS) as pool: results = list(pool.map(run, runs))
for name, code, text in results:
    if code or len(results) < 7: print(f"{name}: {text}", end="")
total, heard = (sum(int(n) for _, _, t in results for n in re.findall(p, t)) for p in (r"(\d+) samples", r"(\d+) of them"))
print(f"{sum(not c for _, c, _ in results)} of {len(results)} {'runs' if arg.r else 'games'} the same; {total / 1e6:.2f} million samples, "
      f"{heard / 1e6:.2f} not silent; {time.time() - began:.0f} s")
sys.exit(any(c for _, c, _ in results))
