"""Writes fpga/console/menu.hex, the menu's program: menu.s, the letters, and the table of serial memories."""
import re
from pathlib import Path

from asm68k import Asm

ROOT = Path(__file__).resolve().parents[1]
WORDS = 4096
font = {int(a, 16): b for a, b in re.findall(r"8'h(\w\w): glyph = 64'h(\w{16})", (ROOT / "fpga/common/font.v").read_text(encoding="utf8"))}
MORE = {"B": "FCC6C6FCC6C6FC00", "J": "1E0C0C0CCCCC7800", "K": "C6CCD8F0D8CCC600", "Q": "7CC6C6C6D6CC7A00", "Y": "6666663C18181800",
        "(": "0C18303030180C00", ")": "30180C0C0C183000", "!": "1818181818001800", "&": "386C3876DCCC7600", "'": "1818300000000000",
        ",": "0000000000181830", "/": "060C183060C08000", "_": "00000000000000FE", "?": "7CC60C1818001800", ":": "0018180018180000",
        "[": "3C30303030303C00", "]": "3C0C0C0C0C0C3C00", "#": "6C6CFE6CFE6C6C00", "$": "187EC07C06FC1800", "%": "62660C1830664600",
        "=": "00007C007C000000", ";": "0018180018183000", '"': "6C6C000000000000", "@": "7CC6DEDEDEC07C00", "^": "10386C0000000000", "*": "00663CFF3C660000"}
font.update({ord(c): g for c, g in MORE.items()})

# Serial memory by the cartridge's number: bytes, page, bytes of address, SCL, SDA in, SDA out (md-touch4's eeprom.c)
WIRES = (("T-081326", 256, 8, 1, 1, 0, 1), ("T-81033", 256, 8, 1, 1, 0, 1), ("T-081276", 256, 8, 1, 8, 0, 0), ("T-81406", 2048, 16, 1, 8, 0, 0),
         ("T-81586", 2048, 16, 1, 8, 0, 0), ("T-081586", 2048, 16, 1, 8, 0, 0), ("T-81476", 8192, 32, 2, 8, 0, 0), ("T-81576", 8192, 32, 2, 8, 0, 0),
         ("T-50176", 128, 4, 0, 6, 7, 7), ("T-50396", 128, 4, 0, 6, 7, 7), ("T-50446", 128, 4, 0, 6, 7, 7), ("T-50516", 128, 4, 0, 6, 7, 7),
         ("T-50606", 128, 4, 0, 6, 7, 7), ("T-12046", 128, 4, 0, 1, 0, 0), ("T-12053", 128, 4, 0, 1, 0, 0), ("MK-1228", 128, 4, 0, 1, 0, 0),
         ("MK-1215", 128, 4, 0, 1, 0, 0), ("G-4060", 128, 4, 0, 1, 0, 0))


def wires(size, page, n, scl, sda_in, sda_out): return n << 30 | (size - 1) << 17 | (page - 1) << 12 | scl << 8 | sda_in << 4 | sda_out


assert wires(128, 4, 0, 1, 0, 0) == 0x00fe3100
text = (ROOT / "fpga/console/menu.s").read_text(encoding="utf8")
for number, *how in WIRES: text += f'\n        dc.l ${wires(*how):x}\n        dc.b "{number}"{",0" * (10 - len(number))}'
text += '\n        dc.l 1\n        dc.b "T-50286",0,0,0\n        dc.l 0\nfont:'
for ch in range(0x20, 0x60): text += f"\n        dc.l ${font.get(ch, MORE['?'])[:8]},${font.get(ch, MORE['?'])[8:]}"
asm = Asm(text + "\n")
top = max(asm.out) + 1
assert top <= 2 * WORDS, f"too long: {top} bytes of {2 * WORDS}"
data = bytes(asm.out.get(i, 0) for i in range(2 * WORDS))
(ROOT / "fpga/console/menu.hex").write_text("".join(f"{data[i] << 8 | data[i + 1]:04x}\n" for i in range(0, len(data), 2)))
print(f"{top} of {2 * WORDS} bytes")
if __name__ == "__main__" and "-v" in __import__("sys").argv:
    for k, v in sorted(asm.names.items(), key=lambda x: x[1]): print(f"{v:06x} {k}")
