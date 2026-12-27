"""Test the Verilog Z80, several runs at once.

  python tools/test_z80.py [-r runs] [-s instructions]     random ones, against md-touch4's core
  python tools/test_z80.py -t [part of a name ...]         SingleStepTests' files (zx-touch7 fetched them, or set Z80_TESTS)
"""
import argparse
import json
import os
import re
import struct
import subprocess
import sys
import time
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = Path(os.environ.get("Z80_SRC", ROOT / "fpga/z80"))
OUT = ROOT / "build" / os.environ.get("Z80_OUT", "z80_sim")
TOUCH = Path(os.environ.get("MD_TOUCH4", ROOT.parent / "md-touch4"))
DATA = Path(os.environ.get("Z80_TESTS", ROOT.parent / "zx-touch7/test/z80/data/sst"))
ZIG = os.environ.get("ZIG", "D:/Github/Tools/zig/ziglang/zig.exe")
OSS = Path(os.environ.get("OSS_CAD_WIN", "D:/Github/Tools/oss-cad-suite"))
JOBS = max(1, (os.cpu_count() or 2) - 2)
SMALL = ROOT / "build/z80_sst"


def shrink(f):
    """A file of JSON as records for sim/test.cpp"""
    to = SMALL / (f.stem + ".bin")
    if to.exists() and to.stat().st_mtime > f.stat().st_mtime: return to
    out = bytearray()
    hl = lambda s, a, b: s[a] << 8 | s[b]
    for t in json.loads(f.read_bytes()):
        for s in (t["initial"], t["final"]):
            out += struct.pack("<13H6B", hl(s, "a", "f"), hl(s, "b", "c"), hl(s, "d", "e"), hl(s, "h", "l"), s["ix"], s["iy"], s["sp"], s["pc"], s["wz"],
                               s["af_"], s["bc_"], s["de_"], s["hl_"], s["i"], s["r"], s["im"], s["iff1"], s["iff2"], s["q"])
        bus, ports = [], list(t.get("ports", []))
        cycles = t["cycles"]
        for i, (a, v, pins) in enumerate(cycles):           # pins: r w m i. What is read is there a T-state later
            if pins[2] == "m": bus.append((a, cycles[i + 1][1] if pins[0] == "r" else v, "R" if pins[0] == "r" else "W"))
        # the port cycles in their place: after the memory cycles that come before them
        for a, v, k in ports:
            at = next((i for i, c in enumerate(cycles) if c[2][3] == "i"), len(cycles))
            n = sum(c[2][2] == "m" for c in cycles[:at])
            bus.insert(n, (a, v, "I" if k == "r" else "O"))
        ram = [t[k]["ram"] for k in ("initial", "final")]
        out += struct.pack("<HBBBB", 0, len(cycles), len(ram[0]), len(ram[1]), len(bus))
        for r in ram:
            for a, v in r: out += struct.pack("<HBB", a, v, 0)
        for a, v, k in bus: out += struct.pack("<HBB", a, v, ord(k))
    to.write_bytes(out)
    return to


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-r", type=int, default=6)
    ap.add_argument("-s", type=int, default=200000)
    ap.add_argument("-t", action="store_true")
    ap.add_argument("names", nargs="*")
    arg = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    SMALL.mkdir(parents=True, exist_ok=True)
    if SRC == ROOT / "fpga/z80": subprocess.run([sys.executable, ROOT / "tools/z80_ucode.py"], check=True)
    (OUT / "z80_ucode.hex").write_bytes((SRC / "z80_ucode.hex").read_bytes())
    env = dict(os.environ, PATH=f"{OSS / 'bin'};{OSS / 'lib'};{os.environ['PATH']}", VERILATOR_ROOT=str(OSS / "share/verilator"))
    subprocess.run([OSS / "bin/verilator_bin.exe", "--cc", "-O3", "--public-flat-rw", "-Wno-fatal", "-Wno-lint", "--Mdir", OUT,
                    "--top-module", "z80", "z80.v"], cwd=SRC, env=env, check=True, stdout=subprocess.DEVNULL)
    inc = OSS / "share/verilator/include"
    exe = OUT / "test.exe"
    subprocess.run([ZIG, "c++", "-std=c++17", "-O2", "-w", "-fno-sanitize=all", "-DVERILATOR=1",
                    *[f"-DVM_{x}=0" for x in ("COVERAGE", "SC", "TRACE", "TRACE_FST", "TRACE_VCD", "TRACE_SAIF")], "-I", OUT, "-I", inc,
                    "-I", inc / "vltstd", "-I", TOUCH / "components/z80", "-o", exe, *OUT.glob("Vz80*.cpp"), inc / "verilated.cpp",
                    inc / "verilated_threads.cpp", SRC / "sim/test.cpp"], check=True)
    if arg.t:
        files = sorted(f for f in DATA.glob("*.json") if not arg.names or any(n == f.stem for n in arg.names))
        with ProcessPoolExecutor(JOBS) as pool: small = list(pool.map(shrink, files, chunksize=8))
        runs = [(f.stem, ["sst", f.as_posix()]) for f in small]
    else: runs = [(f"seed {i + 1}", ["random", str(i + 1), str(arg.s)]) for i in range(arg.r)]

    def run(r):
        p = subprocess.run([exe, *r[1]], cwd=OUT, capture_output=True, text=True)
        return r[0], p.returncode, p.stdout or f"crashed {p.returncode}\n"

    began = time.time()
    with ThreadPoolExecutor(JOBS) as pool: results = list(pool.map(run, runs))
    wrong = [r for r in results if r[1]]
    for name, _, text in wrong[:20]: print(f"{name}: {text}", end="")
    total = sum(int(n) for _, _, t in results for n in re.findall(r"(\d+) (?:instructions|tests)", t))
    print(f"{len(results) - len(wrong)} of {len(results)} runs the same; {total} instructions; {time.time() - began:.0f} s")
    return bool(wrong)


if __name__ == "__main__": sys.exit(main())
