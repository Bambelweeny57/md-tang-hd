"""Writes fpga/mini/rom.hex: the demo for the 68000 and VDP on their own, by hand.

Two planes, the upper with text in a wave (scrolled line by line), the lower a pattern that
moves up and left, and 16 balls. Letters come from fpga/common/font.v.
"""
import math
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WORDS = 2048
code, labels, fixes = {}, {}, []
here = 0


def org(a):
    global here
    here = a


def w(text):
    """Words in hex; >name a branch's 8 bits (in the word's lower half), .name 16 bits from here, =name an address"""
    global here
    for t in text.split():
        m = re.fullmatch(r"([0-9A-F]{2})?([>.=])(\w+)", t)
        if m: fixes.append((here, m[1], m[2], m[3])); code[here] = 0
        else: code[here] = int(t, 16)
        here += 2


def label(name): labels[name] = here


font = {int(a, 16): int(b, 16) for a, b in re.findall(r"8'h(\w\w): glyph = 64'h(\w{16})", (ROOT / "fpga/common/font.v").read_text())}
tiles = [[0] * 64]                                                          # 0: empty


def tile(px): tiles.append(px); return len(tiles) - 1


pattern = [tile([1 + (((x + y) >> 2) + n & 3) if (x ^ y) & 4 or n & 1 else 5 + n % 3 for y in range(8) for x in range(8)]) for n in range(4)]
ball_px = [[0] * 16 for _ in range(16)]
for y in range(16):
    for x in range(16):
        d = math.hypot(x - 7.5, y - 7.5)
        if d < 7.8: ball_px[y][x] = max(8, 15 - int(math.hypot(x - 5, y - 4.5)))
ball = [tile([ball_px[y + 8 * r][x + 8 * c] for y in range(8) for x in range(8)]) for c in range(2) for r in range(2)][0]
letters = {}
text = ["MD-TANG-HD", "A MEGA DRIVE IN AN FPGA"]
for ch in sorted(set("".join(text)) - {" "}):
    g = font[ord(ch)]
    letters[ch] = tile([14 if g >> (63 - i) & 1 else 0 for i in range(64)])


def command(kind, a): return ((kind & 3) << 14 | a & 0x3fff) << 16 | (kind & 0x3c) << 2 | a >> 14


def dma(source, to, words, kind=0x21):
    s, c = source >> 1, command(kind, to)
    return [0x9300 | words & 255, 0x9400 | words >> 8, 0x9500 | s & 255, 0x9600 | s >> 8 & 255, 0x9700 | s >> 16, c >> 16, c & 0xffff]


def put_list(name, words): label(name); w(" ".join(f"{v:04X}" for v in words))


def send(name, count): w(f"45F8 ={name} 70{count - 1:02X} 309A 51C8 FFFC")   # lea list,a2; moveq; move (a2)+,(a0); dbra


SINE, PAL, TILES, TEXT = 0x400, 0x480, 0x500, 0xB00
org(0); w("00FF 0800 0000 0200")
org(0x78); w("0000 =vblank")

org(0x200)
w("41F9 00C0 0004  43F9 00C0 0000  47F8 0400  7E00")                        # a0 control, a1 data, a3 sine, d7 frames
regs = [0x8004, 0x8154, 0x8230, 0x833C, 0x8407, 0x8578, 0x8700, 0x8AFF, 0x8B03, 0x8C81, 0x8D3F, 0x8F01, 0x9001, 0x9100, 0x9200]
send("regs", len(regs) + 5)
w("32BC 0000")                                                              # the fill's data: all of the memory
label("wait"); w("3010 0800 0001 66>wait".replace("66>wait", "66>wait"))
setup = [0x8F02] + dma(TILES, 0, len(tiles) * 16) + dma(PAL, 0, 64, 0x23) \
    + dma(TEXT, 0xC000 + 2 * (64 * 8 + 15), len(text[0])) + dma(TEXT + 64, 0xC000 + 2 * (64 * 11 + 8), len(text[1]))
send("setup", len(setup))
w("20BC 6000 0003  7200")                                                   # plane B
label("fillb"); w(f"3401 EC4A B342 0242 0003 0642 {pattern[0]:04X} 3282 5241 0C41 0800 66>fillb")
w("30BC 8174  46FC 2000")                                                   # picture and interrupt on
label("main"); w("4E72 2000 60>main")

label("vblank"); w("5247  20BC 7C00 0003  3807 4444  303C 00DF  3207 D241")
label("wave"); w("3401 0242 007E 32B3 2000 3284 5441 51C8 .wave")
w("20BC 4000 0010  32BC 0000  3287  45F9 00FF 0000  7000")
label("balls")
w("3200 E749 D247 D241 0241 007E 3433 1000 D442 0642 00E8 34C2")            # y
w("3400 5242 0242 000F 0042 0500 34C2")                                     # 2 x 2 tiles, link
w(f"3400 E65A 0242 E000 0642 {ball:04X} 34C2")                              # priority and palette, tile
w("3400 C4FC 0015 D447 0242 01FF 34C2  5240 0C40 0010 66>balls")            # x
send("sprites", 7)
w("4E73")
put_list("regs", regs + [0x93FF, 0x94FF, 0x9780, 0x4000, 0x0080])
put_list("setup", setup)
put_list("sprites", dma(0xFF0000, 0xF000, 64))
assert here <= SINE, hex(here)

org(SINE); put_list("sine", [round(10 * math.sin(i * math.pi / 32)) & 0xffff for i in range(64)])
org(PAL)
for p in range(4):
    row = [0]
    for i in range(1, 8): row.append([0x200, 0x400, 0x600, 0x420, 0x240, 0x402, 0x622][i - 1])
    for i in range(8, 16): v = (i - 8) * 2 & 14; row.append([v * 0x110 + 14, v * 0x011 + 0xE00, v * 0x101 + 0xE0, v * 0x111][p])
    if p == 0: row[14] = 0xEEE
    put_list(f"pal{p}", row)
org(TILES)
for n, px in enumerate(tiles): put_list(f"tile{n}", [px[i] << 12 | px[i + 1] << 8 | px[i + 2] << 4 | px[i + 3] for i in range(0, 64, 4)])
assert here <= TEXT, hex(here)
for n, t in enumerate(text): org(TEXT + 64 * n); put_list(f"text{n}", [0x8000 | letters[c] if c != " " else 0 for c in t])

for at, first, kind, name in fixes:
    to = labels[name]
    if kind == "=": code[at] = to
    elif kind == ".": code[at] = (to - at) & 0xffff
    else:
        assert -128 <= to - at - 2 < 127, name
        code[at] = int(first, 16) << 8 | (to - at - 2) & 255
(ROOT / "fpga/mini").mkdir(exist_ok=True)
(ROOT / "fpga/mini/rom.hex").write_text("".join(f"{code.get(2 * i, 0):04x}\n" for i in range(WORDS)), newline="\n")
print(f"{len(tiles)} tiles, program ends at {labels['sprites'] + 14:#x}")
