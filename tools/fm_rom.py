"""Writes fpga/fm/fm_rom.hex, the YM2612's tables: 0 log sine, 256 powers of 2, 512 detune, 640 vibrato"""
import math
from pathlib import Path

rnd = lambda x: math.floor(x + 0.5)
D1 = [0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5, 5, 6, 6, 7, 8, 8, 8, 8]
D2 = [1, 1, 1, 1, 2, 2, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5, 5, 6, 6, 7, 8, 8, 9, 10, 11, 12, 13, 14, 16, 16, 16, 16]
D3 = [2, 2, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5, 5, 6, 6, 7, 8, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 20, 22, 22, 22, 22]
VIB = [[0] * 8, [0, 0, 0, 0, 1, 1, 1, 1], [0, 0, 0, 1, 1, 1, 2, 2], [0, 0, 1, 1, 2, 2, 3, 3], [0, 0, 1, 2, 2, 2, 3, 4],
       [0, 0, 2, 3, 4, 4, 5, 6], [0, 0, 4, 6, 8, 8, 10, 12], [0, 0, 8, 12, 16, 16, 20, 24]]
rom = [rnd(-math.log2(math.sin((i + 0.5) * math.pi / 512)) * 256) for i in range(256)]
rom += [rnd(2 ** (-(i + 1) / 256) * 2048) for i in range(256)]
rom += [0] * 32 + D1 + D2 + D3 + sum(VIB, [])
rom += [0] * (1024 - len(rom))
(Path(__file__).resolve().parents[1] / "fpga/fm/fm_rom.hex").write_text("".join(f"{v:03x}\n" for v in rom), newline="\n")
