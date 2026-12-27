"""The Z80's microcode, and its assembler: writes fpga/z80/z80_ucode.hex and z80_ucode.vh.

s(...) is a step: d = a (alu) b, with a bus cycle at address {a, b}, extra T-states and
something special (flags, state) at the same time. j(...) is a jump. A step takes two
clocks of 54 MHz, a T-state is 15 of them: the steps run ahead, and a bus cycle waits
until the T-states before it are over. See fpga/z80/z80.v for the machine.
"""
from pathlib import Path

OUT = Path(__file__).resolve().parents[1] / "fpga/z80"
names = lambda text: {n: i for i, n in enumerate(text.split())}
# HX LX: HL, or IX, IY after a prefix. MH ML: the address of the operand in memory. R1 R2: registers named by the
# opcode. RP, QP: pairs named by it (3 is SP, or AF)
REG = names("B C D E HR LR F A HX LX MH ML R1 R2 F2 RPH RPL QPH QPL DW SPH SPL PCH PCL W Z TH TL I R NONE ZERO")
CONST = names("DB ONE TWO SGN DAAK RSTV C38 CFF")
ALU = names("ADD ADC SUB SBC AND XOR OR PASSB OP ADDL SUBL SH DAA SUBHF AND7X ADD7 NOT STEP STEPL NIB1 NIB2 NIB3 NIB4")
X = names("NONE ALUF INC SZP ROTA CBF ADD16 ADC16 CPL SCF CCF DAAF LDAI LDIF CPI1 CPI2 XYR IO1 IO2 SZXY IOH IOP "
          "IR SETCB SETED SETIX SETIY IND EXX EXAF HALT EI DI IMSET RETN INTA")
BUS = names("NONE M1 RD WR IN OUT")
COND = names("ALWAYS DISP HALT CC JRCC LZ IND I36 BIT RPT RPTC RPTIO IOOP INT2 FC FN")
words, labels, entries = [], {}, []


def L(*n, entry=True):
    for x in n:
        assert x not in labels, x
        labels[x] = len(words)
        if entry: entries.append(x)


def l(*n): L(*n, entry=False)


def pack(*fields):
    v = n = 0
    for x, w in fields:
        assert 0 <= x < 1 << w
        v |= x << n
        n += w
    return v


def s(d="NONE", a="ZERO", b="ZERO", alu="PASSB", x="NONE", bus="NONE", idle=0, end=0):
    bv = 32 + CONST[b] if b in CONST else REG[b]
    words.append((pack((0, 1), (end, 1), (idle, 3), (X[x], 6), (REG[a], 5), (bv, 6), (REG[d], 5), (ALU[alu], 5), (BUS[bus], 3)), None))


def j(cond, to=None, x="NONE", idle=0): words.append((pack((1, 1), (0, 1), (idle, 3), (X[x], 6), (COND[cond], 5)), to))


def go(to, **k): j("ALWAYS", to, **k)


def inc(h, lo, dh=None, dl=None, by="ONE", **k):
    s(dl or lo, lo, by, "ADD")
    s(dh or h, h, "ZERO", "ADDL", **k)


def dec(h, lo, by="ONE", **k):
    s(lo, lo, by, "SUB")
    s(h, h, "ZERO", "SUBL", **k)


def step(h, lo, dh=None, dl=None):                          # up or down, by the opcode
    s(dl or lo, lo, "ONE", "STEP")
    s(dh or h, h, "ZERO", "STEPL")


def imm(d=None, idle=0):                                    # the next byte of the program: into DB, and d
    s(a="PCH", b="PCL", bus="RD", idle=idle)
    inc("PCH", "PCL")
    if d: s(d, b="DB")


def push(r):
    dec("SPH", "SPL")
    s("DW", b=r)
    s(a="SPH", b="SPL", bus="WR")


def pop(d):
    s(a="SPH", b="SPL", bus="RD")
    inc("SPH", "SPL")
    s(d, b="DB")


END = dict(end=1)
L("FETCH"); s(a="PCH", b="PCL", bus="M1")
s("R", "R", "ONE", "ADD7")
j("HALT", "NOP")
inc("PCH", "PCL")
s(x="IR")
j("DISP")
L("NOP"); s(**END)
L("RESET")
for r in ("PCH", "PCL", "I", "R", "W", "Z"): s(r)
for r in ("SPH", "SPL", "A", "F"): s(r, b="CFF")
s(**END)
L("INT"); s("R", "R", "ONE", "ADD7", x="INTA", idle=7)
s("W")
s("Z", b="C38")
l("PUSHPC"); push("PCH"); push("PCL")
j("INT2", "VECTOR")
l("JPWZ"); s("PCL", b="Z"); s("PCH", b="W", **END)
l("VECTOR"); s(a="I", b="CFF", bus="RD")
s("W", "I", "ONE", "ADD")
s("Z", b="DB")
s(a="W", b="ZERO", bus="RD")
s("W", b="DB"); go("JPWZ")

# ---- prefixes
L("PCB"); go("FETCH", x="SETCB")
L("PED"); go("FETCH", x="SETED")
L("PDD"); go("FETCH", x="SETIX")
L("PFD"); go("FETCH", x="SETIY")
L("IDX"); imm()                                             # the address IX + d, then the opcode again
s("Z", "LX", "DB", "ADD"); s("W", "HX", "SGN", "ADDL")
j("I36", "IDX2")
s(idle=5)
l("IDX2"); s(x="IND"); j("DISP")
L("XYCB"); imm()
s("Z", "LX", "DB", "ADD"); s("W", "HX", "SGN", "ADDL")
imm(idle=0)
s(x="IND", idle=2)
s(x="IR")
L("CBM"); s(a="MH", b="ML", bus="RD", idle=1)
s("TL", "W", "DB", "SH", x="CBF")
j("BIT", "NOP")
s("DW", b="TL")
s(a="MH", b="ML", bus="WR")
s("R2", b="TL", **END)
L("CBR"); s("R2", "R2", "R2", "SH", x="CBF", **END)

# ---- loads
L("LDRRNN"); imm("RPL"); imm("RPH"); s(**END)
L("LDRPA"); s("DW", b="A"); s(a="RPH", b="RPL", bus="WR"); s("Z", "RPL", "ONE", "ADD"); s("W", b="A", **END)
L("LDARP"); s(a="RPH", b="RPL", bus="RD"); inc("RPH", "RPL", "W", "Z"); s("A", b="DB", **END)
L("LDNNRR"); imm("Z"); imm("W"); s("DW", b="RPL"); s(a="W", b="Z", bus="WR"); inc("W", "Z")
s("DW", b="RPH"); s(a="W", b="Z", bus="WR", **END)
L("LDRRNNM"); imm("Z"); imm("W"); s(a="W", b="Z", bus="RD"); inc("W", "Z"); s("RPL", b="DB")
s(a="W", b="Z", bus="RD"); s("RPH", b="DB", **END)
L("LDNNA"); imm("Z"); imm("W"); s("DW", b="A"); s(a="W", b="Z", bus="WR"); s("Z", "Z", "ONE", "ADD"); s("W", b="A", **END)
L("LDANN"); imm("Z"); imm("W"); s(a="W", b="Z", bus="RD"); inc("W", "Z"); s("A", b="DB", **END)
L("LDRN"); imm("R1"); s(**END)
L("LDMN"); imm("DW"); j("IND", "LDMN2"); go("LDMN3")
l("LDMN2"); s(idle=2)
l("LDMN3"); s(a="MH", b="ML", bus="WR", **END)
L("LDRR"); s("R1", b="R2", **END)
L("LDRM"); s(a="MH", b="ML", bus="RD"); s("R1", b="DB", **END)
L("LDMR"); s("DW", b="R2"); go("LDMN3")
L("LDSPHL"); s("SPL", b="LX"); s("SPH", b="HX", idle=2, **END)
L("PUSH"); s(idle=1); push("QPH"); push("QPL"); s(**END)
L("POP"); pop("QPL"); pop("QPH"); s(**END)
L("EXAF"); s("TL", b="F"); s("F", b="F2"); s("F2", b="TL", x="EXAF", **END)
L("EXX"); s(x="EXX", **END)
L("EXDEHL"); s("TH", b="HR"); s("TL", b="LR"); s("HR", b="D"); s("LR", b="E"); s("D", b="TH"); s("E", b="TL", **END)
L("EXSP"); s(a="SPH", b="SPL", bus="RD"); inc("SPH", "SPL", "W", "Z"); s("TL", b="DB")
s(a="W", b="Z", bus="RD", idle=1); s("TH", b="DB"); s("DW", b="HX"); s(a="W", b="Z", bus="WR")
s("DW", b="LX"); s(a="SPH", b="SPL", bus="WR", idle=2)
s("LX", b="TL"); s("Z", b="TL"); s("HX", b="TH"); s("W", b="TH", **END)

# ---- arithmetic
L("INCRR"); inc("RPH", "RPL", idle=2, **END)
L("DECRR"); dec("RPH", "RPL", idle=2, **END)
L("ADDHL"); inc("HX", "LX", "W", "Z"); s("LX", "LX", "RPL", "ADD"); s("HX", "HX", "RPH", "ADDL", x="ADD16", idle=7, **END)
L("ADCHL"); inc("HX", "LX", "W", "Z"); s("LX", "LX", "RPL", "ADC"); s("HX", "HX", "RPH", "ADDL", x="ADC16", idle=7, **END)
L("SBCHL"); inc("HX", "LX", "W", "Z"); s("LX", "LX", "RPL", "SBC"); s("HX", "HX", "RPH", "SUBL", x="ADC16", idle=7, **END)
L("INCR"); s("R1", "R1", "ONE", "ADD", x="INC", **END)
L("DECR"); s("R1", "R1", "ONE", "SUB", x="INC", **END)
L("INCM"); s(a="MH", b="ML", bus="RD", idle=1); s("TL", b="DB"); s("DW", "TL", "ONE", "ADD", x="INC"); go("LDMN3")
L("DECM"); s(a="MH", b="ML", bus="RD", idle=1); s("TL", b="DB"); s("DW", "TL", "ONE", "SUB", x="INC"); go("LDMN3")
L("ALUR"); s("A", "A", "R2", "OP", x="ALUF", **END)
L("ALUM"); s(a="MH", b="ML", bus="RD"); s("A", "A", "DB", "OP", x="ALUF", **END)
L("ALUN"); imm(); s("A", "A", "DB", "OP", x="ALUF", **END)
L("ROTA"); s("A", "A", "A", "SH", x="ROTA", **END)
L("DAA"); s("A", "A", "DAAK", "DAA", x="DAAF", **END)
L("CPL"); s("A", "A", "A", "NOT", x="CPL", **END)
L("SCF"); s(b="A", x="SCF", **END)
L("CCF"); s(b="A", x="CCF", **END)
L("NEG"); s("A", "ZERO", "A", "SUB", x="ALUF", **END)

# ---- jumps
L("DJNZ"); s("B", "B", "ONE", "SUB", idle=1); imm(); s(b="B"); j("LZ", "NOP"); go("JRT")
L("JR"); imm(); j("JRCC", "JRT"); s(**END)
l("JRT"); s("PCL", "PCL", "DB", "ADD"); s("PCH", "PCH", "SGN", "ADDL", idle=5); s("Z", b="PCL"); s("W", b="PCH", **END)
L("JP"); imm("Z"); imm("W"); j("CC", "JPWZ"); s(**END)
L("JPHL"); s("PCL", b="LX"); s("PCH", b="HX", **END)
L("CALL"); imm("Z"); imm("W"); j("CC", "CALLT"); s(**END)
l("CALLT"); go("PUSHPC", idle=1)
L("RST"); s("Z", b="RSTV", idle=1); s("W"); go("PUSHPC")
L("RETCC"); s(idle=1); j("CC", "RET"); s(**END)
L("RETN"); s(x="RETN")
L("RET"); pop("Z"); pop("W"); go("JPWZ")

# ---- control, input, output
L("HALT"); s(x="HALT", **END)
L("DI"); s(x="DI", **END)
L("EI"); s(x="EI", **END)
L("IM"); s(x="IMSET", **END)
L("LDIA"); s("I", b="A", idle=1, **END)
L("LDRA"); s("R", b="A", idle=1, **END)
L("LDAI"); s("A", b="I", x="LDAI", idle=1, **END)
L("LDAR"); s("A", b="R", x="LDAI", idle=1, **END)
L("OUTNA"); imm(); s("DW", b="A"); s(a="A", b="DB", bus="OUT"); s("Z", "Z", "DB"); s("Z", "Z", "ONE", "ADD"); s("W", b="A", **END)
L("INAN"); imm("TL"); s(a="A", b="TL", bus="IN"); s("Z", "TL", "ONE", "ADD"); s("W", "A", "ZERO", "ADDL"); s("A", b="DB", **END)
L("INRC"); s(a="B", b="C", bus="IN"); inc("B", "C", "W", "Z"); s("R1", b="DB", x="SZP", **END)
L("OUTCR"); s("DW", b="R1")
l("OUTC"); s(a="B", b="C", bus="OUT"); inc("B", "C", "W", "Z", **END)
L("OUTC0"); s("DW"); go("OUTC")
L("RRD"); s(a="HX", b="LX", bus="RD", idle=4); inc("HX", "LX", "W", "Z"); s("DW", "A", "DB", "NIB1")
s(a="HX", b="LX", bus="WR"); s("A", "A", "DB", "NIB2"); s(b="A", x="SZP", **END)
L("RLD"); s(a="HX", b="LX", bus="RD", idle=4); inc("HX", "LX", "W", "Z"); s("DW", "A", "DB", "NIB3")
s(a="HX", b="LX", bus="WR"); s("A", "A", "DB", "NIB4"); s(b="A", x="SZP", **END)

# ---- blocks
L("LDI"); s(a="HX", b="LX", bus="RD"); s("DW", b="DB"); s(a="D", b="E", bus="WR", idle=2)
step("HX", "LX"); step("D", "E"); dec("B", "C"); s(a="B", b="C", alu="OR"); s(a="A", b="DB", alu="ADD", x="LDIF")
j("RPT", "REPEAT"); s(**END)
L("CPI"); s(a="HX", b="LX", bus="RD", idle=5); s("TL", "A", "DB", "SUB", x="CPI1")
step("HX", "LX"); step("W", "Z"); dec("B", "C"); s(a="B", b="C", alu="OR"); s(a="TL", b="ZERO", alu="SUBHF", x="CPI2")
j("RPTC", "REPEAT"); s(**END)
l("REPEAT"); dec("PCH", "PCL", by="TWO", idle=5); inc("PCH", "PCL", "W", "Z"); s(b="PCH", x="XYR")
j("IOOP", "REPIO"); s(**END)
L("INI"); s("Z", "C", "ONE", "STEP", idle=1); s("W", "B", "ZERO", "STEPL"); s(a="B", b="C", bus="IN"); s("DW", b="DB")
s(a="HX", b="LX", bus="WR"); s("B", "B", "ONE", "SUB"); step("HX", "LX"); s("TH", "Z", "DB", "ADD", x="IO1")
l("IOTAIL"); s(a="TH", b="B", alu="AND7X", x="IO2"); s(b="B", x="SZXY"); j("RPTIO", "REPEAT"); s(**END)
L("OUTI"); s(idle=1); s(a="HX", b="LX", bus="RD"); s("B", "B", "ONE", "SUB"); step("B", "C", "W", "Z"); s("DW", b="DB")
s(a="B", b="C", bus="OUT"); step("HX", "LX"); s("TH", "LX", "DB", "ADD", x="IO1"); go("IOTAIL")
l("REPIO"); j("FC", "REPC"); s(a="B", alu="AND7X", x="IOP", **END)
l("REPC"); j("FN", "REPN"); s("TH", "B", "ONE", "ADD", x="IOH"); go("REPP")
l("REPN"); s("TH", "B", "ONE", "SUB", x="IOH")
l("REPP"); s(a="TH", alu="AND7X", x="IOP", **END)

assert len(words) <= 512, len(words)
rom = [w | (labels[to] if to else 0) << 26 for w, to in words]
rom += [rom[labels["NOP"]]] * (512 - len(rom))
OUT.mkdir(exist_ok=True)
(OUT / "z80_ucode.hex").write_text("".join(f"{v:09x}\n" for v in rom), newline="\n")
with open(OUT / "z80_ucode.vh", "w", newline="\n") as f:
    f.write("// Made by tools/z80_ucode.py: do not edit\n")
    for n in entries: f.write(f"localparam [8:0] U_{n} = 9'd{labels[n]};\n")
    for table, prefix, w in ((ALU, "A", 5), (X, "X", 6), (COND, "C", 5), (BUS, "B", 3), (REG, "R", 5), (CONST, "K", 3)):
        for n, v in table.items(): f.write(f"localparam [{w - 1}:0] {prefix}_{n} = {w}'d{v};\n")
print(f"{len(words)} of 512 steps")
