"""The menu with an SD card made of a file, in simulation: lists, loads and starts games, and what comes into
memory is compared. python tools/test_menu.py   writes build/menu.png (PILLOW: its folder)"""
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import make_card
from asm68k import Asm

ROOT = Path(__file__).resolve().parents[1]
FPGA, OUT = ROOT / "fpga", ROOT / "build" / "menu_sim"
TOUCH = Path(os.environ.get("MD_TOUCH4", ROOT.parent / "md-touch4"))
ZIG = os.environ.get("ZIG", "D:/Github/Tools/zig/ziglang/zig.exe")
OSS = Path(os.environ.get("OSS_CAD_WIN", "D:/Github/Tools/oss-cad-suite"))
OUT.mkdir(parents=True, exist_ok=True)
names = subprocess.run([sys.executable, ROOT / "tools/menu.py", "-v"], check=True, capture_output=True, text=True).stdout
print(names.splitlines()[-1])
oops = re.search(r"(?m)^(?:\W*([0-9a-fA-F]+)\s+oops|oops\W+([0-9a-fA-F]+))\b", names)
for name in ("fm/fm_rom.hex", "m68k/ucode.hex", "z80/z80_ucode.hex", "console/menu.hex"): (OUT / Path(name).name).write_bytes((FPGA / name).read_bytes())
sources = [FPGA / f for f in ("console/console.v", "console/boot.v", "console/loader.v", "common/uart_rx.v", "common/uart_tx.v", "machine/machine.v",
                              "machine/eeprom.v", "vdp/vdp.v", "vdp/vdp_draw.v", "fm/fm.v", "z80/z80.v", "z80/zbus.v", "psg/psg.v",
                              "common/mix48.v", "m68k/m68k.v", "m68k/m68k_decode.v")]
harness, exe = FPGA / "console/sim/test.cpp", OUT / "test.exe"
if not exe.exists() or exe.stat().st_mtime < max(f.stat().st_mtime for f in [*sources, harness]):
    env = dict(os.environ, PATH=f"{OSS / 'bin'};{OSS / 'lib'};{os.environ['PATH']}", VERILATOR_ROOT=str(OSS / "share/verilator"))
    (OUT / "public.vlt").write_text("`verilator_config\n" + "".join(f'public_flat_{k} -module "console" -var "{v}"\n' for v, k in (
        ("tx_send", "rd"), ("tx_d", "rd"), ("start", "rd"), ("cart", "rd"))) + 'public_flat_rw -module "loader" -var "pads"\npublic_flat_rd -module "m68k" -var "pc"\npublic_flat_rd -module "machine" -var "c_addr"\n')
    subprocess.run([OSS / "bin/verilator_bin.exe", "--cc", "-O3", "--x-assign", "fast", "--x-initial", "fast", "-Wno-fatal", "-Wno-lint", "-Wno-MULTIDRIVEN",
                    "--Mdir", OUT, f"-I{FPGA / 'm68k'}", f"-I{FPGA / 'z80'}", "--top-module", "console", OUT / "public.vlt", *sources],
                   env=env, check=True, stdout=subprocess.DEVNULL)
    inc = OSS / "share/verilator/include"

    def compile_one(f):
        o = OUT / (f.stem + ".o")
        subprocess.run([ZIG, "c++", "-std=c++17", "-O3", "-march=native", "-w", "-fno-sanitize=all", "-DVERILATOR=1",
                        *[f"-DVM_{x}=0" for x in ("COVERAGE", "SC", "TRACE", "TRACE_FST", "TRACE_VCD", "TRACE_SAIF")],
                        "-I", OUT, "-I", inc, "-I", inc / "vltstd", "-c", f, "-o", o], check=True)
        return o
    with ThreadPoolExecutor(6) as pool: objects = list(pool.map(compile_one, [*OUT.glob("Vconsole*.cpp"), harness, inc / "verilated.cpp", inc / "verilated_threads.cpp"]))
    subprocess.run([ZIG, "c++", "-o", exe, *objects], check=True)

# play.py's rules for the cartridge, without its serial port
text = (ROOT / "tools/play.py").read_text(encoding="utf8")
rules = {"arg": type("A", (), {"region": ""})}
exec(text[text.index("WIRES = ("):text.index("def plain")], rules)


def game(name): return next((TOUCH / "games").glob(name)).read_bytes()


beast = game("Altered Beast (UE).md")
save = bytes(range(256)) * 256
small = lambda k, **at: bytes([k]) * 0x100 + bytes(0x80) + b"GM 00000000-00" + bytes(0x62) + b"JUE" + bytes(0x20d) + bytes([k]) * (600 + k)
filler = {f"Filler Game Number {i} with a Rather Long Name (UE).md": small(i) for i in range(60)}
tree = {"GAMES": {**filler, "Altered Beast (UE).md": beast, "Altered Beast (UE).srm": save, "Zoo": {"INNER.BIN": small(200), "notes.txt": b"no game"},
                  "readme.txt": b"nothing", "\u30bd Game.md": small(99)}, "music.mp3": bytes(5000)}
A, DOWN, UP, B = 0x40, 2, 1, 0x10
holy, wily = game("Evander Holyfield*"), next(iter((TOUCH / "games").glob("*Wily Wars*")), None)
saver = next((f for f in sorted((TOUCH / "games").glob("*")) if f.stat().st_size <= 0x100000 and (lambda r: r[0x1b0:0x1b2] == b"RA" and r[0x1b2] == 0xf8)(f.read_bytes())), None)
pal = next((f for f in sorted((TOUCH / "games").glob("*")) if f.stat().st_size <= 0x80000 and f.read_bytes()[0x1f0:0x1f3].strip() == b"E"), None)
jobs = {  # name: (tree, card's shape, kind of card, frames, presses, game expected, save)
    "list": (tree, {}, 1, 90, ["shot=30", "40:2:3", "46:2:3", "shot=55", "60:1:3", "66:1:3", "72:0x40:3", "shot=88"], None, None),
    "beast": (tree, {}, 1, 400, ["30:2:3", "36:2:3", "42:0x40:3"], beast, save),
    "old card": (tree, dict(per_cluster=1, clusters=20000, partition=0), 0, 500, ["40:2:3", "46:2:3", "52:0x40:3"], beast, save),
    "faults": (tree, dict(per_cluster=64, clusters=2000), 3, 500, ["40:2:3", "46:2:3", "52:0x40:3"], beast, save),
    "serial": ({"Holy.gen": holy}, {}, 1, 400, ["30:0x40:3"], holy, None),
    "no card": (tree, {}, 2, 30, ["shot=28"], None, None),
}
for name, f in (("battery", saver), ("pal", pal)):
    if f: jobs[name] = ({f.name: f.read_bytes(), f.stem + "2.srm": save}, {}, 1, 400, ["30:0x40:3"], f.read_bytes(), None)
# A cartridge that reads both ports, TH high and low, again and again into the work RAM
reader = Asm("""
        dc.l $01000000,start
        org $100
        dc.b "SEGA MEGA DRIVE "
        org $1f0
        dc.b "JUE"
        org $200
start:  move.w #$2700,sr
        lea $a10003,a0
        move.b #$40,6(a0)
        move.b #$40,8(a0)
again:  lea $ff0000,a1
        moveq #$40,d0
        bsr both
        moveq #0,d0
        bsr both
        bra again
both:   move.b d0,(a0)
        move.b d0,2(a0)
        nop
        nop
        move.b (a0),(a1)+
        move.b 2(a0),(a1)+
        rts
""").out
reader = bytes(reader.get(i, 0) for i in range(max(reader) + 1)).ljust(1024, b"\0")
# Buttons of both pads at the end, by the pads' own wires. PC: the same from the PC. SWITCH: back to the menu
jobs["pads"] = jobs["pads pc"] = ({"A.MD": reader}, {}, 1, 200, ["30:0x40:3", "190:0x9ac5:99"], None, None)
jobs["switch"] = ({"A.MD": reader}, {}, 1, 215, ["30:0x40:3"], None, None)
if len(sys.argv) > 1: jobs = {k: v for k, v in jobs.items() if k in sys.argv[1:]}


def run(item):
    name, (tree, shape, kind, frames, presses, want, saved) = item
    d = OUT / name.replace(" ", "_")
    d.mkdir(exist_ok=True)
    for h in OUT.glob("*.hex"): (d / h.name).write_bytes(h.read_bytes())
    make_card.make(d / "card.img", tree, **shape)
    env = dict(os.environ, OOPS=oops[1] or oops[2], **({"STOP": "1"} if want else {}), **({"PINS": "1"} if name in ("pads", "switch") else {}),
               **({"MENU": "190:10"} if name == "switch" else {}))
    out = subprocess.run([exe, "card.img", str(frames), str(kind), *presses], cwd=d, env=env, capture_output=True, text=True, timeout=540).stdout.replace("\r", "")
    wrong = re.findall(r"WRONG.*", out)[:3]
    if ("NO SD CARD" in out) != (kind == 2) or "CANNOT" in out: wrong.append("the card")
    if name in ("pads", "pads pc"):
        pad1, pad2 = 0xc5, 0x9a
        def read(b, th): return 0x40 | ~b & 63 if th else ~((b >> 6) << 4 | 12 | b & 3) & 63
        saw = (d / "memory.bin").read_bytes()[0x7e0000:0x7e0004]
        if saw != bytes([read(pad1, 1), read(pad2, 1), read(pad1, 0), read(pad2, 0)]) or out.count("MENU") != 1: wrong.append(f"the pads: {saw.hex()}")
    if name == "switch" and (out.count("MENU") != 2 or "GO" not in out[:out.rindex("MENU")] or "menu 1" not in out): wrong.append("the switch")
    if want:
        m = (d / "memory.bin").read_bytes()
        end = 0x400000
        if m[:end] != want + b"\xff" * (end - len(want)): wrong.append("the game in memory")
        if m[0x7f0000:] != (saved or b"\xff" * 0x10000): wrong.append("the save in memory")
        cart = re.search(r"CART (\w+)", out)[1]
        if cart != rules["cartridge"](want)[0].hex(): wrong.append(f"cartridge {cart}, not {rules['cartridge'](want)[0].hex()}")
        if "started" not in out: wrong.append("did not start")
    (d / "card.img").unlink()
    return name, wrong, out


began = time.time()
with ThreadPoolExecutor(6) as pool: results = list(pool.map(run, jobs.items()))
for name, wrong, out in results: print(f"{name}: {'WRONG: ' + '; '.join(wrong) if wrong else 'good'}   ({' | '.join(l for l in out.splitlines() if 'cart' not in l.lower())[:200]})")
print(f"{time.time() - began:.0f} s")
if os.environ.get("PILLOW"):
    sys.path.insert(0, os.environ["PILLOW"])
    from PIL import Image
    shots = sorted(OUT.glob("*/shot_*.ppm"))
    sheet = Image.new("RGB", (650, 234 * -(-len(shots) // 2)), "gray")
    for i, s in enumerate(shots): sheet.paste(Image.open(s), (i % 2 * 325, i // 2 * 234))
    sheet.save(ROOT / "build/menu.png")
sys.exit(any(w for _, w, _ in results))
