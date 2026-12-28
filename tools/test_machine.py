"""Play games on the Verilog machine and in md-touch4's emulator, several at once, and compare the pictures.

  python tools/test_machine.py [-f frames] [-n games] [-w window] [part of a name ...] [frame:buttons:length ...]

Each picture has to be in the emulator's game too, at most so many frames sooner or later. The last
pictures (ours, the emulator's) are put together in build/machine_<n>.png if Pillow is there (PILLOW: its folder).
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
FPGA, OUT = ROOT / "fpga", ROOT / "build" / "machine_sim"
TOUCH = Path(os.environ.get("MD_TOUCH4", ROOT.parent / "md-touch4"))
ZIG = os.environ.get("ZIG", "D:/Github/Tools/zig/ziglang/zig.exe")
OSS = Path(os.environ.get("OSS_CAD_WIN", "D:/Github/Tools/oss-cad-suite"))
JOBS = max(1, (os.cpu_count() or 2) - 2)

ap = argparse.ArgumentParser()
ap.add_argument("-f", type=int, default=300)
ap.add_argument("-n", type=int, default=0)
ap.add_argument("-w", type=int, default=30)
ap.add_argument("-l", type=int, default=3440, help="clocks in a line; 3420 is the emulator's")
ap.add_argument("-k", type=int, default=0, help="the emulator plays so many frames first, and the machine goes on from there")
ap.add_argument("-s", action="store_true", help="with the sound made; without it only the FM's timers go")
ap.add_argument("names", nargs="*")
arg = ap.parse_args()
inputs = [a for a in arg.names if re.fullmatch(r"\d+:\w+:\d+", a)]
names = [a for a in arg.names if a not in inputs]

OUT = OUT.with_name(f"machine_sim{arg.l}{'s' if arg.s else ''}")
OUT.mkdir(parents=True, exist_ok=True)
for name in ("fm/fm_rom.hex", "m68k/ucode.hex", "z80/z80_ucode.hex"): (OUT / Path(name).name).write_bytes((FPGA / name).read_bytes())
sources = [FPGA / f for f in ("machine/machine.v", "machine/eeprom.v", "vdp/vdp.v", "vdp/vdp_draw.v", "fm/fm.v", "z80/z80.v", "z80/zbus.v", "psg/psg.v",
                              "common/mix48.v", "m68k/m68k.v", "m68k/m68k_decode.v")]
if not arg.s:
    # Quicker: no sound, but the FM's timers stay, as programs wait for them
    whole = (FPGA / "fm/fm.v").read_text(encoding="utf8")
    timers = whole[whole.index("    // ---- timers"):]
    timers = timers[:timers.index("\n    end\n") + 9]
    quiet = OUT / "quiet.v"
    text = """module fm (input clk, input reset, input we, input [1:0] a, input [7:0] d, output [7:0] status, output sample,
           output signed [16:0] left, output signed [16:0] right);
    reg [9:0] t = 0;
    reg [8:0] ra = 0;
    assign sample = t == 1007, left = 0, right = 0;
    wire wr = we && a[0], g = !ra[8];
    wire [7:0] r = ra[7:0];
    always @(posedge clk) begin
        t <= reset || sample ? 10'd0 : t + 1'b1;
        if (reset) ra <= 0; else if (we && !a[0]) ra <= {a[1], d};
    end
""" + timers + """endmodule
module psg (input clk, input reset, input we, input [7:0] d, output [13:0] out);
    assign out = 0;
endmodule
module mix48 (input clk, input reset, input signed [16:0] fm_l, input signed [16:0] fm_r, input [13:0] psg, output tick,
              output signed [15:0] left, output signed [15:0] right);
    assign tick = 0, left = 0, right = 0;
endmodule
"""
    if not quiet.exists() or quiet.read_text() != text: quiet.write_text(text)
    sources = [f for f in sources if f.stem not in ("fm", "psg", "mix48")] + [quiet]
harness = FPGA / "machine/sim/test.cpp"
comp = TOUCH / "components"
emulator = [f for f in sorted((comp / "megadrive").glob("*.c")) if f.name not in ("sound.c", "eeprom.c")] + [FPGA / f"machine/sim/{n}_state.c" for n in ("sound", "eeprom")]
FIN = re.search(r"U_FIN = 9'd(\d+)", (FPGA / "m68k/ucode.vh").read_text())[1]
exe = OUT / "test.exe"
newest = max(f.stat().st_mtime for f in [*sources, harness, Path(__file__), *emulator, *FPGA.glob("*/*.hex"), *FPGA.glob("*/*.vh")])
if not exe.exists() or exe.stat().st_mtime < newest:
    env = dict(os.environ, PATH=f"{OSS / 'bin'};{OSS / 'lib'};{os.environ['PATH']}", VERILATOR_ROOT=str(OSS / "share/verilator"))
    # What the harness reads and writes from outside
    public = {"machine": "ce c_as c_addr dma_bus win io_data io_ctrl bank sram_on mem_done",
              "m68k": "ack pc halted r0 r1 r2 fx fn fz fv fc s tr im irh irc phase busy bc as we prog faulted uw rom",
              "vdp": "dma r addr code pending fill cram vsram vs_now line hc odd hint_due vflag virq over hit", "vram8": "m",
              "zbus": "ram bank want mine run", "z80": "regs ba bx f iff1 iff2 im q halt ei phase fin rd wr",
              "eeprom": "scl sda out", "fm": "ra ta tb tc flags na nb"}
    (OUT / "public.vlt").write_text("`verilator_config\n" + "".join(
        f'public_flat_{"rd" if v in "ce c_as c_addr dma_bus win ack fin".split() else "rw"} -module "{m}" -var "{v}"\n' for m in public for v in public[m].split()))
    subprocess.run([OSS / "bin/verilator_bin.exe", "--cc", "-O3", "--x-assign", "fast", "--x-initial", "fast", "-Wno-fatal", "-Wno-lint", "-Wno-MULTIDRIVEN",
                    "--Mdir", OUT, f"-I{FPGA / 'm68k'}", f"-I{FPGA / 'z80'}", f"-GLINE={arg.l}",
                    "--top-module", "machine", OUT / "public.vlt", *sources], env=env, check=True, stdout=subprocess.DEVNULL)
    inc = OSS / "share/verilator/include"
    dirs = [x for d in ("megadrive", "m68k", "z80") for x in ("-I", comp / d)]

    def compile_one(f):
        o = OUT / (f.stem + ".o")
        cmd = [ZIG, "cc", "-std=gnu11"] if f.suffix == ".c" else [
            ZIG, "c++", "-std=c++17", *[f"-DVM_{x}=0" for x in ("COVERAGE", "SC", "TRACE", "TRACE_FST", "TRACE_VCD", "TRACE_SAIF")],
            "-DVERILATOR=1", f"-DLINE={arg.l}", "-I", OUT, "-I", inc, "-I", inc / "vltstd"]
        subprocess.run([*cmd, "-O3", "-march=native", "-w", "-fno-sanitize=all", *dirs, "-c", f, "-o", o], check=True)
        return o
    with ThreadPoolExecutor(JOBS) as pool:
        objects = list(pool.map(compile_one, [*OUT.glob("Vmachine*.cpp"), harness, inc / "verilated.cpp", inc / "verilated_threads.cpp", *emulator]))
    subprocess.run([ZIG, "c++", "-o", exe, *objects], check=True)

games = sorted(f for d in ("games", "roms") for f in (TOUCH / d).rglob("*") if f.suffix.lower() in (".bin", ".md", ".gen", ".smd"))
if names: games = [g for g in games if any(n.lower() in g.name.lower() for n in names)]
if arg.n and arg.n < len(games): games = [games[i * len(games) // arg.n] for i in range(arg.n)]


def run(job):
    i, g = job
    try:
        r = subprocess.run([exe, g, str(arg.k), str(arg.f), str(arg.w), f"last{i}.ppm", FIN, *inputs], cwd=OUT, capture_output=True, text=True, timeout=3600)
        return r.returncode, r.stdout or f"crashed {r.returncode}\n"
    except subprocess.TimeoutExpired:
        return 9, "took too long\n"


for f in OUT.glob("last*.ppm"): f.unlink()
began = time.time()
with ThreadPoolExecutor(JOBS) as pool:
    results = list(pool.map(run, enumerate(games)))
for g, (code, text) in zip(games, results): print(f"{'     ' if not code else 'LOOK '}{g.stem[:40]}: {text}", end="")
print(f"{sum(not c for c, _ in results)} of {len(results)} games alike; {time.time() - began:.0f} s")
if os.environ.get("PILLOW"): sys.path.insert(0, os.environ["PILLOW"])
try:
    from PIL import Image, ImageDraw
except ImportError:
    sys.exit(any(c for c, _ in results))
for n in range(0, len(games), 24):
    sheet = Image.new("RGB", (3 * 490, 8 * 194), "gray")
    draw = ImageDraw.Draw(sheet)
    for k in range(n, min(n + 24, len(games))):
        x, y = (k - n) % 3 * 490, (k - n) // 3 * 194
        f = OUT / f"last{k}.ppm"
        if f.exists(): sheet.paste(Image.open(f).resize((480, 180)), (x, y + 12))
        draw.text((x, y), games[k].stem[:60], "yellow")
    sheet.save(ROOT / f"build/machine_{n // 24}.png")
sys.exit(any(c for c, _ in results))
