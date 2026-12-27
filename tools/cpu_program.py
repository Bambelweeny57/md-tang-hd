"""Writes fpga/cpu/program.hex: a small 68000 program, by hand"""
from pathlib import Path

parts = {
    0x000: "0000 0800 0000 0100",                       # stack, start
    0x078: "0000 0180",                                 # interrupt level 6
    0x100: "41F8 E000  7E00  46FC 2000 "                # lea uart,a0; moveq #0,d7; move #$2000,sr
           "4E72 2000  43F8 01C0  6100 008C "           # 10A: stop; lea text,a1; bsr puts
           "7063  7200  D240  51C8 FFFC "               # d1 = 99 + 98 + ...
           "3001  6100 002C "
           "343C 04D2  C4FC 162E  84FC 03E8 "           # 1234 mulu 5678 divu 1000
           "3002  6100 001A  4842  3002  6100 0012 "
           "3007  6100 000C  700A  6100 0046  60BC",    # the interrupts, new line, bra 10A
    0x150: "2600  7803  E95B  700F  C043  103B 0014  6130  51CC FFF2  7020  6028",     # puthex, a space after
    0x170: "0123456789ABCDEF".encode().hex(),
    0x180: "5247  4E73",                                # addq #1,d7; rte
    0x190: "0810 0000  66FA  1080  4E75",               # putc: wait while busy
    0x1A0: "1019  6704  61EA  60F8  4E75",              # puts
    0x1C0: "68000: \0".encode().hex(),
}
mem = bytearray(2048)
for at, text in parts.items():
    code = bytes.fromhex(text)
    mem[at:at + len(code)] = code
out = Path(__file__).resolve().parents[1] / "fpga/cpu/program.hex"
out.write_text("".join(mem[i:i + 2].hex() + "\n" for i in range(0, 2048, 2)), newline="\n")
