"""Send a game to the board over USB serial and start it (fpga/console).

  python tools/play.py COM17 game.md [frame:buttons:length ...]     buttons as in test_machine.py, by the PC's clock
  python tools/play.py COM17 --keys        hold the buttons with the PC's keyboard: arrows, A S D, Enter; Esc ends

A game that was sent stays until the board is loaded anew; every block is checked and sent again if it was wrong.
"""
import argparse
import ctypes
import re
import sys
import time
from pathlib import Path

import serial

ap = argparse.ArgumentParser()
ap.add_argument("port")
ap.add_argument("game", nargs="?")
ap.add_argument("presses", nargs="*")
ap.add_argument("--keys", action="store_true")
ap.add_argument("--region", default="", help="J, U or E")
arg = ap.parse_args()

BLOCK = 0x4000
port = serial.Serial(arg.port, 2000000, timeout=2)
time.sleep(0.1)
port.reset_input_buffer()


def total(data):
    s = 0
    for b in data: s = ((s << 1 | s >> 15) + b) & 0xffff
    return s


def answer(want=0):
    r = port.read(3)
    return len(r) == 3 and r[:1] == b"K" and r[1] << 8 | r[2] == want if want else r == b"K\0\0"


def command(text, *numbers, data=b""):
    port.write(text.encode() + b"".join(n.to_bytes(3, "big") for n in numbers) + data)


def must(text, *numbers, data=b"", wait=2):
    port.timeout = wait
    command(text, *numbers, data=data)
    if not answer(): sys.exit(f"the board does not answer {text}")
    port.timeout = 2


def check(at, data):
    """What is in memory has to be this"""
    command("R", at, len(data))
    got = port.read(len(data))
    s = port.read(3)
    return got == data and s == b"K" + total(data).to_bytes(2, "big")


# ---- The cartridge: the same rules as md-touch4's md.c and eeprom.c
WIRES = (  # serial number, bytes, page, bytes of address, SCL, SDA in, SDA out
    ("T-081326", 256, 8, 1, 1, 0, 1), ("T-81033", 256, 8, 1, 1, 0, 1), ("T-081276", 256, 8, 1, 8, 0, 0), ("T-81406", 2048, 16, 1, 8, 0, 0),
    ("T-81586", 2048, 16, 1, 8, 0, 0), ("T-081586", 2048, 16, 1, 8, 0, 0), ("T-81476", 8192, 32, 2, 8, 0, 0), ("T-81576", 8192, 32, 2, 8, 0, 0),
    ("T-50176", 128, 4, 0, 6, 7, 7), ("T-50396", 128, 4, 0, 6, 7, 7), ("T-50446", 128, 4, 0, 6, 7, 7), ("T-50516", 128, 4, 0, 6, 7, 7),
    ("T-50606", 128, 4, 0, 6, 7, 7), ("T-12046", 128, 4, 0, 1, 0, 0), ("T-12053", 128, 4, 0, 1, 0, 0), ("MK-1228", 128, 4, 0, 1, 0, 0),
    ("MK-1215", 128, 4, 0, 1, 0, 0), ("G-4060", 128, 4, 0, 1, 0, 0))


def cartridge(rom):
    text = rom[0x1f0:0x1f3].decode("latin1")
    have = {c for c in text if c in "JUE"}
    if text[0] in "0123456789ABCDF":
        bits = int(text[0], 16)
        have |= {c for c, b in (("J", 1), ("U", 4), ("E", 8)) if bits & b}
    region = arg.region or next((c for c in "UJE" if c in have), "U")
    first, last = 1, 0
    ra = rom[0x1b0:0x1b2] == b"RA"
    if ra:
        a, b = (int.from_bytes(rom[k:k + 4], "big") for k in (0x1b4, 0x1b8))
        if a >= 0x200000 and b < 0x400000 and 0 <= b - a < 0x10000: first, last = a & ~1, b | 1
    serial_no = rom[0x183:0x18e].decode("latin1").lstrip(" ")
    if serial_no.startswith("T-50286"): first, last = 0x200000, 0x203fff
    wires = next((w[1:] for w in WIRES if serial_no.startswith(w[0])), (128, 4, 0, 1, 0, 0) if ra and rom[0x1b2] == 0xe8 else None)
    ee = 0
    if wires:
        size, page, n, scl, sda_in, sda_out = wires
        ee = n << 30 | (size - 1) << 17 | (page - 1) << 12 | scl << 8 | sda_in << 4 | sda_out
    sram = first < last and not wires
    flags = (region == "E") << 7 | (region != "J") << 6 | (len(rom) > 0x400000) << 5 | sram << 4 | (sram and len(rom) <= first) << 3 | bool(wires) << 2
    return bytes([flags]) + first.to_bytes(3, "big") + last.to_bytes(3, "big") + ee.to_bytes(4, "big"), region


def plain(f):
    if len(f) % 0x4000 == 512 and f[8:10] == b"\xaa\xbb":          # .smd: blocks with the odd bytes first
        out = bytearray(f[512:])
        for at in range(0, len(out) - 0x3fff, 0x4000):
            b = f[512 + at:512 + at + 0x4000]
            out[at + 1:at + 0x4001:2] = b[:0x2000]
            out[at:at + 0x4000:2] = b[0x2000:]
        f = bytes(out)
    return f[:len(f) & ~1]


def send(rom):
    began = time.time()
    must("S")
    size = len(rom)
    again = 0
    for at in range(0, size, BLOCK):
        part = rom[at:at + BLOCK]
        for _ in range(5):
            command("W", at, len(part), data=part)
            if answer(total(part)): break
            again += 1
            time.sleep(0.1)
            port.write(bytes(BLOCK + 8))                            # end a command that still waits for bytes
            time.sleep(0.1)
            port.reset_input_buffer()
        else: sys.exit(f"cannot send the block at {at:06x}")
    if size < 0x7e0000: must("F", size, 0x7e0000 - size, data=b"\xff", wait=5)
    must("F", 0x7e0000, 0x20000, data=b"\0")
    config, region = cartridge(rom)
    must("C", data=config)
    for at in range(0, size, max(BLOCK, size // 16 & ~1)):          # samples of it, read back
        if not check(at, rom[at:at + 256]): sys.exit(f"what is in memory at {at:06x} is not what was sent")
    must("P", data=bytes(2))
    must("G")
    print(f"{size // 1024} KB, region {region}, {time.time() - began:.1f} s{f', {again} blocks sent again' if again else ''}")


if arg.game:
    rom = plain(Path(arg.game).read_bytes())
    send(rom)
    start = time.time()
    events = []
    for p in arg.presses:
        at, buttons, length = re.fullmatch(r"(\d+):(\w+):(\d+)", p).groups()
        events += [(int(at), int(buttons, 0), 1), (int(at) + int(length), int(buttons, 0), 0)]
    held = 0
    for at, buttons, down in sorted(events):
        time.sleep(max(0, start + at / 59.92 - time.time()))
        held = held | buttons if down else held & ~buttons
        must("P", data=bytes([held, 0]))
if arg.keys:
    KEYS = (0x26, 0x28, 0x25, 0x27, 0x53, 0x44, 0x41, 0x0d)         # up down left right B C A START
    down = ctypes.windll.user32.GetAsyncKeyState
    held = 0
    print("arrows, A S D, Enter; Esc ends")
    while not down(0x1b) & 0x8000:
        now = sum(1 << i for i, k in enumerate(KEYS) if down(k) & 0x8000)
        if now != held: must("P", data=bytes([now, 0]))
        held = now
        time.sleep(0.005)
