"""Test the Verilog VDP against md-touch4's, with real games, several at once.

  python tools/test_vdp.py [-f frames] [-e every] [-n games] [part of a name ...]
  python tools/test_vdp.py -r 60      nonsense instead of games: 60 runs with seeds of their own

Everything a game does to the VDP is done to both. Compared: the memories after
each frame, and all pixels of every so many frames. -n 40 takes 40 games spread
over the folder; without it all of them.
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
SRC, OUT = ROOT / "fpga" / "vdp", ROOT / "build" / "vdp_sim"
TOUCH = Path(os.environ.get("MD_TOUCH4", ROOT.parent / "md-touch4"))
ZIG = os.environ.get("ZIG", "D:/Github/Tools/zig/ziglang/zig.exe")
OSS = Path(os.environ.get("OSS_CAD_WIN", "D:/Github/Tools/oss-cad-suite"))
JOBS = max(1, (os.cpu_count() or 2) - 2)

ap = argparse.ArgumentParser()
ap.add_argument("-f", type=int, default=600)
ap.add_argument("-e", type=int, default=75)
ap.add_argument("-n", type=int, default=0)
ap.add_argument("-r", type=int, default=0)
ap.add_argument("names", nargs="*")
arg = ap.parse_args()

OUT.mkdir(parents=True, exist_ok=True)
env = dict(os.environ, PATH=f"{OSS / 'bin'};{OSS / 'lib'};{os.environ['PATH']}", VERILATOR_ROOT=str(OSS / "share/verilator"))
subprocess.run([OSS / "bin/verilator_bin.exe", "--cc", "-O3", "--public-flat-rw", "-Wno-fatal", "-Wno-lint", "-Wno-MULTIDRIVEN",
                "--Mdir", OUT, "--top-module", "vdp", "vdp.v", "vdp_draw.v"], cwd=SRC, env=env, check=True, stdout=subprocess.DEVNULL)
inc = OSS / "share/verilator/include"
comp = TOUCH / "components"
own = [*OUT.glob("Vvdp*.cpp"), SRC / "sim/test.cpp"]
fixed = [inc / "verilated.cpp", inc / "verilated_threads.cpp", *(comp / "megadrive").glob("*.c")]
RENAME = [f"-D{n}=c_{n}" for n in ("vdp_write_data", "vdp_write_control", "vdp_read_data", "vdp_read_status", "vdp_draw_line")]


def compile_one(f):
    o = OUT / (f.stem + ".o")
    if f in fixed and o.exists() and o.stat().st_mtime > f.stat().st_mtime:
        return o                                        # not ours to change: once
    dirs = [x for d in ("megadrive", "m68k", "z80") for x in ("-I", comp / d)]
    if f.suffix == ".c":
        cmd = [ZIG, "cc", "-std=gnu11", *(RENAME if f.name == "vdp.c" else [])]
    else:
        cmd = [ZIG, "c++", "-std=c++17", *[f"-DVM_{x}=0" for x in ("COVERAGE", "SC", "TRACE", "TRACE_FST", "TRACE_VCD", "TRACE_SAIF")],
               "-DVERILATOR=1", "-I", OUT, "-I", inc, "-I", inc / "vltstd"]
    subprocess.run([*cmd, "-O2", "-w", "-fno-sanitize=all", *dirs, "-c", f, "-o", o], check=True)
    return o


with ThreadPoolExecutor(JOBS) as pool:
    objects = list(pool.map(compile_one, own + fixed))
exe = OUT / "test.exe"
subprocess.run([ZIG, "c++", "-o", exe, *objects], check=True)

games = sorted(f for d in ("games", "roms") for f in (TOUCH / d).rglob("*") if f.suffix.lower() in (".bin", ".md", ".gen", ".smd"))
if arg.names: games = [g for g in games if any(n.lower() in g.name.lower() for n in arg.names)]
if arg.n and arg.n < len(games): games = [games[i * len(games) // arg.n] for i in range(arg.n)]


if arg.r: games = [Path(f"seed {i + 1}") for i in range(arg.r)]


def run(g):
    try:
        what = ["random", g.stem.split()[1], "60"] if arg.r else [g, str(arg.f), str(arg.e)]
        r = subprocess.run([exe, *what], capture_output=True, text=True, timeout=300)
        return g.stem, r.returncode, r.stdout or f"crashed {r.returncode}\n"
    except subprocess.TimeoutExpired:
        return g.stem, 9, "took too long\n"


began = time.time()
with ThreadPoolExecutor(JOBS) as pool:
    results = list(pool.map(run, games))
for name, code, text in results:
    if code or len(results) < 6: print(f"{name}\n{text}", end="")
px = sum(int(n) for _, _, t in results for n in re.findall(r"(\d+) pixels compared", t))
most = max([int(n) for _, _, t in results for n in re.findall(r"takes (\d+) clocks", t)] or [0])
print(f"{sum(not c for _, c, _ in results)} of {len(results)} {'runs' if arg.r else 'games'} the same; {px / 1e6:.0f} million pixels; "
      f"a line takes {most} clocks at most; {time.time() - began:.0f} s")
sys.exit(any(c for _, c, _ in results))
