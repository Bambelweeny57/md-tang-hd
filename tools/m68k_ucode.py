"""The 68000's microcode, and its assembler.

  python tools/m68k_ucode.py      writes fpga/m68k/ucode.hex and ucode.vh

One u(...) is one step: an ALU operation a op b -> d, and at the same time a bus
cycle and the choice of the next step. See fpga/m68k/m68k.v for the machine.

  a, b, d   DX AX DY AY (registers named by the opcode's two fields), SP USP,
            AT S T U (temporaries: address, source, ...), XN (index register),
            MR (next of MOVEM's list), ZERO, PC (a and d only)
  b also    IRC (the word after the opcode, in both halves), DB (word read, both
            halves), SR IR Q TVEC LVEC AST MAR MUL
  mod       sign extension of b: w, b, x (index: w or none), s (w if the size is W)
  k         takes the place of b in the ALU (b is still what a write sends):
            a number, 'step' (1, 2, 4) or 'mask' (1 << cnt)
  sz        of the ALU, its flags and what is written to d: op (the opcode's) B W L,
            H (upper half) and B1 (bits 8-15) only for writing
  bus       RD, WRL WRH WRB1 (which part of b), PF (IRC <- [PC], PC += 2),
            RPF (IRC <- [address]), I2 I4 (nothing, for 2 or 4 clocks), IACK
  at        address: 'a', or the ALU's 'result'
  wait      until the running bus cycle has its data (by itself with IRC, XN and DB)
  go        next step: a label, or END (next opcode), EA, EX (as decoded)
  cond, t   if cond then t, else go
"""
import re
from pathlib import Path

OUT = Path(__file__).resolve().parents[1] / "fpga" / "m68k"
REG = dict(DX=0, AX=1, DY=2, AY=3, SP=4, USP=5, AT=6, S=7, T=8, U=9, XN=10, MR=11, ZERO=12, PC=13, NONE=14)
MISC = dict(SR=0, IR=1, Q=2, TVEC=3, LVEC=4, AST=5, MAR=6, MUL=7)
ALU = dict(PASSB=0, ADD=1, SUB=2, CMP=3, AND=4, OR=5, EOR=6, NOT=7, ANDN=8, ADDX=9, SUBX=10, ABCD=11, SBCD=12,
           SHIFT=16, SHI0=17, SWAP=18, BTST=19, PASSA=20, SCC=21, OP=31)
SIZE = dict(B=0, W=1, L=2, op=3, H=4, B1=5)
BUS = {None: 0, "RD": 1, "WRL": 2, "WRH": 3, "WRB1": 4, "PF": 5, "RPF": 6, "I2": 7, "I4": 8, "IACK": 9}
COND = {None: 0, "LONG": 1, "CC": 2, "RI": 3, "CNT0": 4, "CNT1": 5, "LE": 6, "TC": 7, "TZ": 8, "TN": 9, "PI": 10,
        "C4": 11, "VF": 12, "TLT": 13, "IRQ": 14}
SP = {None: 0, "LDSR": 1, "LDCCR": 2, "SETS": 3, "LISTLD": 4, "LISTNX": 5, "CNTLD": 6, "CNTDEC": 7, "MULLD": 8,
      "OVF": 9, "RESET": 10, "IMASK": 11}
MOD = {None: 0, "w": 1, "b": 2, "x": 3, "s": 4}
SEQ = dict(END=1, EA=2, EX=3)

steps, labels, pending = [], {}, []


def L(*names):
    pending.extend(names)


def u(go=None, a="ZERO", b="ZERO", d="NONE", alu="PASSB", k=None, mod=None, sz="L", f=0, bus=None, at="a",
      wait=None, old=0, cond=None, t=None, sp=None):
    bsrc, reg, misc = 0, 0, 0
    if b in REG: reg = REG[b]
    elif b == "IRC": bsrc = 1
    elif b == "DB": bsrc = 2
    else: bsrc, misc = 3, MISC[b]
    if wait is None: wait = int(b in ("IRC", "DB", "XN") and not old)
    ksel, lit = 0, 0
    if k == "step": ksel = 2
    elif k == "mask": ksel = 3
    elif k is not None: ksel, lit = 1, k
    fields = [(REG[a], 4), (reg, 4), (bsrc, 2), (misc, 3), (MOD[mod], 3), (ksel, 2), (lit, 8), (ALU[alu], 5), (f, 1),
              (REG[d], 4), (SIZE[sz], 3), (BUS[bus], 4), (int(at == "result"), 1), (wait, 1), (SP[sp], 4),
              (COND[cond], 4), (SEQ.get(go, 0), 2),
              (int(alu != "PASSB" or k is not None or b != "ZERO"), 1)]     # sets the flags TC TZ TN TLT look at
    word = n = 0
    for v, w in fields:
        assert 0 <= v < 1 << w
        word |= v << n
        n += w
    global WIDTH
    WIDTH = n
    for name in pending:
        assert name not in labels, name
        labels[name] = len(steps)
    pending.clear()
    steps.append((word, go, cond, t))


# ---- Reading the operand: into S, its address into AT. Labels EA0-EA11 are modes 0-6, then 7.0-7.4
RDL = dict(cond="LONG", t="L2", go="LDW")
L("EA0"); u("EX", b="DY", d="S")
L("EA1"); u("EX", b="AY", d="S")
L("EA2"); u(a="AY", alu="PASSA", d="AT", bus="RD", **RDL)
L("EA3"); u(a="AY", alu="PASSA", d="AT", bus="RD")
u(a="AY", k="step", alu="ADD", d="AY", **RDL)
L("EA4"); u("EA2", a="AY", k="step", alu="SUB", d="AY", bus="I2")
L("EA5"); u(a="AY", b="IRC", mod="w", alu="ADD", d="AT", bus="PF")
L("RDAT"); u(a="AT", bus="RD", **RDL)
L("EA6"); u(a="AY", b="IRC", mod="b", alu="ADD", d="AT", bus="I2")
L("IX2"); u("RDAT", a="AT", b="XN", mod="x", alu="ADD", d="AT", bus="PF", wait=0)
L("EA7"); u("RDAT", b="IRC", mod="w", d="AT", bus="PF")
L("EA8"); u(b="IRC", d="AT", sz="H", bus="PF")
u("RDAT", b="IRC", d="AT", sz="W", bus="PF")
L("EA9"); u(a="PC", k=2, alu="SUB", d="AT")
u("RDAT", a="AT", b="IRC", mod="w", alu="ADD", d="AT", bus="PF")
L("EA10"); u(a="PC", k=2, alu="SUB", d="AT", bus="I2")
u("IX2", a="AT", b="IRC", mod="b", alu="ADD", d="AT", wait=0)
L("EA11"); u(b="IRC", d="S", bus="PF", cond="LONG", t="IML", go="EXJ")
L("IML"); u("EX", b="IRC", d="S", sz="W", bus="PF")
L("EXJ"); u("EX")
L("EAJ"); u("EA")
L("LDW"); u("EX", b="DB", d="S")
L("L2"); u(a="AT", k=2, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="S", sz="H")
u("EX", b="DB", d="S", sz="W")

# ---- Only the address, into AT: LEA, PEA, MOVEM
L("AD2", "AD3", "AD4"); u("EX", a="AY", alu="PASSA", d="AT")
L("AD5"); u("EX", a="AY", b="IRC", mod="w", alu="ADD", d="AT", bus="PF")
L("AD6"); u(a="AY", b="IRC", mod="b", alu="ADD", d="AT", bus="I2")
L("AX2"); u("EX", a="AT", b="XN", mod="x", alu="ADD", d="AT", bus="PF", wait=0)
L("AD7"); u("EX", b="IRC", mod="w", d="AT", bus="PF")
L("AD8"); u(b="IRC", d="AT", sz="H", bus="PF")
u("EX", b="IRC", d="AT", sz="W", bus="PF")
L("AD9"); u(a="PC", k=2, alu="SUB", d="AT")
u("EX", a="AT", b="IRC", mod="w", alu="ADD", d="AT", bus="PF")
L("AD10"); u(a="PC", k=2, alu="SUB", d="AT", bus="I2", wait=1)
u("AX2", a="AT", b="IRC", mod="b", alu="ADD", d="AT", wait=0)

# ---- JMP and JSR: the same without fetching what will not be used
L("JP2"); u("EX", a="AY", alu="PASSA", d="AT")
L("JP5"); u("EX", a="AY", b="IRC", mod="w", alu="ADD", d="AT", bus="I2")
L("JP6"); u(a="AY", b="IRC", mod="b", alu="ADD", d="AT", bus="I2")
L("JX2"); u("EX", a="AT", b="XN", mod="x", alu="ADD", d="AT", bus="I4", wait=0)
L("JP7"); u("EX", b="IRC", mod="w", d="AT", bus="I2")
L("JP8"); u(b="IRC", d="AT", sz="H", bus="PF")
u("EX", b="IRC", d="AT", sz="W")
L("JP9"); u(a="PC", k=2, alu="SUB", d="AT", bus="I2")
u("EX", a="AT", b="IRC", mod="w", alu="ADD", d="AT", wait=0)
L("JP10"); u(a="PC", k=2, alu="SUB", d="AT", bus="I2")
u("JX2", a="AT", b="IRC", mod="b", alu="ADD", d="AT", wait=0)

L("JMP"); u(a="AT", bus="RPF")
u(a="AT", k=2, alu="ADD", d="PC")
L("PFF"); u("FIN", bus="PF")
L("FIN"); u("END", wait=1)
L("JSRA"); u(a="AT", bus="RPF")                         # (An): the word after was not used
u("JSR2", a="PC", k=2, alu="SUB", d="T")
L("JSR"); u(a="AT", bus="RPF")
u(a="PC", alu="PASSA", d="T")
L("JSR2"); u(a="AT", k=2, alu="ADD", d="PC")
u(a="SP", k=4, alu="SUB", d="SP")
u(a="SP", b="T", bus="WRH")
u("PFF", a="SP", b="T", k=2, alu="ADD", bus="WRL", at="result")

# ---- What comes before the operand
L("TI"); u(b="IRC", d="T", bus="PF", cond="LONG", t="TI2", go="EAJ")
L("TI2"); u("EA", b="IRC", d="T", sz="W", bus="PF")
L("TDX"); u("EA", b="DX", d="T")
L("TQ"); u("EA", b="Q", d="T")
L("BITD"); u("EA", b="DX", sp="CNTLD")
L("BITI"); u("EA", b="IRC", sp="CNTLD", bus="PF")
L("SHQ"); u("EX", b="Q", sp="CNTLD")
L("LIST"); u("EA", b="IRC", sp="LISTLD", bus="PF")

# ---- Arithmetic and logic
L("I2F"); u("FIN", bus="I2")
L("I4F"); u("FIN", bus="I4")
L("ALD"); u("FIN", a="DX", b="S", alu="OP", d="DX", sz="op", f=1, bus="PF", cond="LONG", t="LRI")
L("LRI"); u("I2F", cond="RI", t="I4F")
L("CMPD"); u("FIN", a="DX", b="S", alu="OP", sz="op", f=1, bus="PF", cond="LONG", t="I2F")
L("ALR"); u("FIN", a="DY", b="T", alu="OP", d="DY", sz="op", f=1, bus="PF", cond="LONG", t="I4F")
L("CMPIR"); u("FIN", a="DY", b="T", alu="OP", sz="op", f=1, bus="PF", cond="LONG", t="I2F")
L("CMPIM"); u("FIN", a="S", b="T", alu="OP", sz="op", f=1, bus="PF")
STORE = dict(cond="LONG", t="WL", go="WS")
L("ALM"); u(a="S", b="T", alu="OP", d="S", sz="op", f=1, bus="PF", **STORE)
L("WS"); u("FIN", a="AT", b="S", bus="WRL")
L("WL"); u(a="AT", b="S", k=2, alu="ADD", bus="WRL", at="result")
u("FIN", a="AT", b="S", bus="WRH")
L("ADQA"); u("I4F", a="AY", b="T", alu="OP", d="AY", bus="PF")
L("ADDA"); u("I4F", a="AX", b="S", mod="s", alu="OP", d="AX", bus="PF", cond="LONG", t="LRI")
L("CMPA"); u("I2F", a="AX", b="S", mod="s", alu="CMP", f=1, bus="PF")
L("CMPMW"); u(a="AY", k="step", alu="ADD", d="AY", bus="RD")
u(b="DB", d="S")
u(a="AX", k="step", alu="ADD", d="AX", bus="RD")
u(b="DB", d="T")
L("CMPT"); u("FIN", a="T", b="S", alu="CMP", sz="op", f=1, bus="PF")
L("CMPML"); u(a="AY", bus="RD")
u(a="AY", k=2, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="S", sz="H")
u(a="AY", k=4, alu="ADD", d="AY")
u(b="DB", d="S", sz="W")
u(a="AX", bus="RD")
u(a="AX", k=2, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="T", sz="H")
u(a="AX", k=4, alu="ADD", d="AX")
u("CMPT", b="DB", d="T", sz="W")
L("XMW"); u(a="AY", k="step", alu="SUB", d="AY", bus="I2")         # ADDX, SUBX, ABCD, SBCD -(Ay),-(Ax)
u(a="AY", bus="RD")
u(a="AX", k="step", alu="SUB", d="AX")
u(b="DB", d="S")
u(a="AX", bus="RD")
u(b="DB", d="T")
u(a="T", b="S", alu="OP", d="T", sz="op", f=1, bus="PF")
u("FIN", a="AX", b="T", bus="WRL")
L("XML"); u(a="AY", k=2, alu="SUB", d="AY", bus="I2")
u(a="AY", bus="RD")
u(a="AY", k=2, alu="SUB", d="AY")
u(a="AY", bus="RD")
u(b="DB", old=1, d="S", sz="W")
u(a="AX", k=2, alu="SUB", d="AX")
u(a="AX", bus="RD")
u(b="DB", old=1, d="S", sz="H")
u(a="AX", k=2, alu="SUB", d="AX")
u(a="AX", bus="RD")
u(b="DB", old=1, d="T", sz="W")
u(b="DB", d="T", sz="H")
u(a="T", b="S", alu="OP", d="T", f=1)
u(a="AX", b="T", k=2, alu="ADD", bus="WRL", at="result")
u(bus="PF")
u("FIN", a="AX", b="T", bus="WRH")
L("XR"); u("FIN", a="DX", b="DY", alu="OP", d="DX", sz="op", f=1, bus="PF", cond="LONG", t="I4F")
L("BCDR"); u("I2F", a="DX", b="DY", alu="OP", d="DX", sz="op", f=1, bus="PF")
L("UNR"); u("FIN", b="DY", alu="OP", d="DY", sz="op", f=1, bus="PF", cond="LONG", t="I2F")
L("NBCDR"); u("I2F", b="DY", alu="OP", d="DY", sz="op", f=1, bus="PF")
L("UNM"); u(b="S", alu="OP", d="S", sz="op", f=1, bus="PF", **STORE)
L("TST"); u("FIN", b="S", sz="op", f=1, bus="PF")
L("TASR"); u(b="DY", sz="B", f=1)
u("FIN", a="DY", k=0x80, alu="OR", d="DY", sz="B", bus="PF")
L("TASM"); u(b="S", sz="B", f=1, bus="I2")
u(a="S", k=0x80, alu="OR", d="S")
u("PFF", a="AT", b="S", bus="WRL")
L("SCCR"); u("FIN", alu="SCC", d="DY", sz="B", bus="PF", cond="CC", t="I2F")
L("SCCM"); u("WS", alu="SCC", d="S", sz="B", bus="PF")
L("EXTW"); u("FIN", b="DY", mod="b", d="DY", sz="W", f=1, bus="PF")
L("EXTL"); u("FIN", b="DY", mod="w", d="DY", f=1, bus="PF")
L("SWAP"); u("FIN", b="DY", alu="SWAP", d="DY", f=1, bus="PF")
L("MOVEQ"); u("FIN", b="IR", mod="b", d="DX", f=1, bus="PF")
L("EXGD"); u(b="DX", d="S")
u(b="DY", d="DX", bus="PF")
u("FIN", b="S", d="DY", bus="I2")
L("EXGA"); u(b="AX", d="S")
u(b="AY", d="AX", bus="PF")
u("FIN", b="S", d="AY", bus="I2")
L("EXGM"); u(b="DX", d="S")
u(b="AY", d="DX", bus="PF")
u("FIN", b="S", d="AY", bus="I2")

# ---- Bits, shifts
L("BTR"); u("I2F", a="DY", k="mask", alu="BTST", f=1, bus="PF")
L("BMR"); u(a="DY", k="mask", alu="BTST", f=1, bus="PF")
u("FIN", a="DY", k="mask", alu="OP", d="DY", bus="I2", cond="C4", t="I2F")
L("BCR"); u(a="DY", k="mask", alu="BTST", f=1, bus="PF")
u(a="DY", k="mask", alu="OP", d="DY", bus="I2")
u("FIN", bus="I2", cond="C4", t="I2F")
L("BTRD"); u("BTR", b="DX", sp="CNTLD")
L("BTID"); u("BTI", b="DX", sp="CNTLD")
L("BTMD"); u(b="DX", sp="CNTLD")
L("BTM"); u("FIN", a="S", k="mask", alu="BTST", sz="B", f=1, bus="PF")
L("BTI"); u("I2F", a="S", k="mask", alu="BTST", sz="B", f=1, bus="PF")
L("BMM"); u(a="S", k="mask", alu="BTST", sz="B", f=1, bus="PF")
u("WS", a="S", k="mask", alu="OP", d="S", sz="B")
L("SHR"); u(a="DY", alu="SHI0", sz="op", f=1, bus="PF")
u("SH2", bus="I2", cond="LONG", t="SH1")
L("SH1"); u("SH2", bus="I2")
L("SH2"); u("SHLP", cond="CNT0", t="FIN")
L("SHLP"); u("SHLP", a="DY", alu="SHIFT", d="DY", sz="op", f=1, bus="I2", sp="CNTDEC", cond="CNT1", t="FIN")
L("SHM"); u(a="S", alu="SHI0", sz="W", f=1)
u("WS", a="S", alu="SHIFT", d="S", sz="W", f=1, bus="PF")

# ---- Multiply: the product at once, then the time it takes, by the ones in the source
L("MULU"); u(a="DX", b="S", sp="MULLD", bus="PF")
u("MUL2", b="S", d="T")
L("MULS"); u(a="DX", b="S", sp="MULLD", bus="PF")
u(a="S", b="S", alu="ADD", d="T", sz="W")
u(a="T", b="S", alu="EOR", d="T")
L("MUL2"); u(b="MUL", d="DX", f=1)
u(k=16, sp="CNTLD", bus="I2")
L("MULT"); u(a="T", b="T", alu="ADD", d="T", sz="W", bus="I2", sp="CNTDEC")
u("MUL0", cond="TC", t="MUL1")
L("MUL0"); u("MULT", cond="CNT0", t="FIN")
L("MUL1"); u("MULT", bus="I2", cond="CNT0", t="FIN")

# ---- Divide. T: the rest above, the quotient below; S: the divisor in the upper half
L("DIVU"); u(b="S", sz="W", bus="I4")
u("DVU1", cond="TZ", t="DIVZ")
L("DVU1"); u(b="S", alu="SWAP", d="S")
u(k=0, d="S", sz="W")
u(b="DX", d="T")
u(a="T", b="S", alu="SUB")
u("DOVF", cond="TC", t="DVU2")
L("DOVF"); u(bus="I2")
L("DOV2"); u("FIN", sp="OVF", bus="PF")
L("DVU2"); u(k=16, sp="CNTLD", bus="I4")
L("DVUL"); u(a="T", b="T", alu="ADD", d="T", bus="I4", sp="CNTDEC")
u("DVU3", a="T", b="S", alu="SUB", d="U", cond="TC", t="DVUS")
L("DVUS"); u("DVUL", a="U", k=1, alu="ADD", d="T", cond="CNT0", t="DVUE")          # a one came out: no need to compare
L("DVU3"); u("DVUY", cond="TC", t="DVUN")
L("DVUY"); u("DVUI", a="U", k=1, alu="ADD", d="T", cond="CNT0", t="DVUE")
L("DVUI"); u("DVUL", bus="I2")
L("DVUN"); u("DVUJ", cond="CNT0", t="DVUE")
L("DVUJ"); u("DVUL", bus="I4")
L("DVUE"); u(b="T", d="DX")
u("FIN", b="T", sz="W", f=1, bus="PF")

L("DIVS"); u(b="S", mod="w", d="AT", bus="I4")
u("DVS1", cond="TZ", t="DIVZ")
L("DVS1"); u(b="DX", d="T")
u("DVS2", cond="TN", t="DVSN")
L("DVSN"); u("DVS2", b="T", alu="SUB", d="T", bus="I2")
L("DVS2"); u(b="AT", d="S")
u("DVS3", cond="TN", t="DVSM")
L("DVSM"); u("DVS3", b="S", alu="SUB", d="S")
L("DVS3"); u(b="S", alu="SWAP", d="S", bus="I4")
u(k=0, d="S", sz="W")
u(a="T", b="S", alu="SUB")
u("DOV2", cond="TC", t="DVS4", bus="I4")
L("DVS4"); u(k=16, sp="CNTLD")
u(b="AT")
u("DVS5", cond="TN", t="DVS7", bus="I4")
L("DVS5"); u(b="DX")
u("DVSL", cond="TN", t="DVS6")
L("DVS6"); u("DVS7", bus="I2")
L("DVS7"); u("DVSL", bus="I2")
L("DVSL"); u(a="T", b="T", alu="ADD", d="T", bus="I4", sp="CNTDEC")
u(a="T", b="S", alu="SUB", d="U")
u("DVSY", cond="TC", t="DVSZ")
L("DVSY"); u("DVSL", a="U", k=1, alu="ADD", d="T", bus="I2", cond="CNT0", t="DVSE")
L("DVSZ"); u("DVSI", bus="I2", cond="CNT0", t="DVSE")
L("DVSI"); u("DVSL", bus="I2")
L("DVSE"); u(b="T", d="U", bus="I4")                              # the quotient with its sign into U
u(a="AT", b="DX", alu="EOR", d="AT")                    # (AT's upper half is all sign)
u("DVSP", cond="TN", t="DVSQ")
L("DVSP"); u(b="U", sz="W")                             # positive: not above 7FFF
u("DVSR", cond="TN", t="DOV2")
L("DVSQ"); u(b="U", alu="SUB", d="U", sz="W")           # negative: not above 8000
u("DVSV", cond="TN", t="DVSR")
L("DVSV"); u("DOV2", cond="TZ", t="DVSR")
L("DVSR"); u(b="DX")
u("DVSX", b="T", alu="SWAP", d="T", cond="TN", t="DVSW")
L("DVSW"); u("DVSX", b="T", alu="SUB", d="T", sz="W")   # the rest has the dividend's sign
L("DVSX"); u(b="T", alu="SWAP", d="DX")
u("FIN", b="U", d="DX", sz="W", f=1, bus="PF")

# ---- MOVE: by where it goes. S has the value
FS = dict(b="S", sz="op", f=1)
L("MVD"); u("FIN", d="DX", bus="PF", **FS)
L("MVA"); u("FIN", b="S", mod="s", d="AX", bus="PF")
L("MV2W"); u("PFF", a="AX", bus="WRL", **FS)
L("MV2L"); u(a="AX", bus="WRH", **FS)
u("PFF", a="AX", b="S", k=2, alu="ADD", bus="WRL", at="result")
L("MV3W"); u(a="AX", bus="WRL", **FS)
u("PFF", a="AX", k="step", alu="ADD", d="AX")
L("MV3L"); u(a="AX", bus="WRH", **FS)
u(a="AX", b="S", k=2, alu="ADD", bus="WRL", at="result")
u("PFF", a="AX", k=4, alu="ADD", d="AX")
L("MV4W"); u(bus="PF", **FS)
u("FIN", a="AX", b="S", k="step", alu="SUB", d="AX", bus="WRL", at="result")
L("MV4L"); u(bus="PF", **FS)
u(a="AX", b="S", k=2, alu="SUB", d="AX", bus="WRL", at="result")
u("FIN", a="AX", b="S", k=2, alu="SUB", d="AX", bus="WRH", at="result")
TO = dict(cond="LONG", t="MVTL", go="MVTW")
L("MV5"); u(a="AX", b="IRC", mod="w", alu="ADD", d="AT", bus="PF", **TO)
L("MVTW"); u("PFF", a="AT", bus="WRL", **FS)
L("MVTL"); u(a="AT", bus="WRH", **FS)
u("PFF", a="AT", b="S", k=2, alu="ADD", bus="WRL", at="result")
L("MV6"); u(a="AX", b="IRC", mod="b", alu="ADD", d="AT", bus="I2")
u(a="AT", b="XN", mod="x", alu="ADD", d="AT", bus="PF", wait=0, **TO)
L("MV7"); u(b="IRC", mod="w", d="AT", bus="PF", **TO)
L("MV8"); u("MV8M", b="IRC", d="AT", sz="H", bus="PF", cond="RI", t="MV8R")
L("MV8R"); u(b="IRC", d="AT", sz="W", bus="PF", **TO)
L("MV8M"); u(b="IRC", d="AT", sz="W", cond="LONG", t="MV8L", go="MV8W")     # from memory: it writes before it fetches
L("MV8W"); u("PF2", a="AT", bus="WRL", **FS)
L("MV8L"); u(a="AT", bus="WRH", **FS)
u("PF2", a="AT", b="S", k=2, alu="ADD", bus="WRL", at="result")
L("PF2"); u("PFF", bus="PF")

# ---- LEA, PEA, MOVEM, MOVEP
L("LEAX"); u("LEA", bus="I2")
L("LEA"); u("FIN", b="AT", d="AX", bus="PF")
L("PEAX"); u("PEA", bus="I2")
L("PEA"); u(a="SP", k=4, alu="SUB", d="SP", bus="PF")
u(a="SP", b="AT", bus="WRH")
u("FIN", a="SP", b="AT", k=2, alu="ADD", bus="WRL", at="result")
L("PEAA"); u(a="SP", k=4, alu="SUB", d="SP")
u(a="SP", b="AT", bus="WRH")
u("PFF", a="SP", b="AT", k=2, alu="ADD", bus="WRL", at="result")
L("MMOW"); u("MMOW1", cond="LE", t="PFF")
L("MMOW1"); u(a="AT", b="MR", bus="WRL", sp="LISTNX")
u("MMOW1", a="AT", k=2, alu="ADD", d="AT", cond="LE", t="PFF")
L("MMOL"); u("MMOL1", cond="LE", t="PFF")
L("MMOL1"); u(a="AT", b="MR", bus="WRH")
u(a="AT", b="MR", k=2, alu="ADD", bus="WRL", at="result", sp="LISTNX")
u("MMOL1", a="AT", k=4, alu="ADD", d="AT", cond="LE", t="PFF")
L("MMPW"); u("MMPW1", cond="LE", t="MMPE")
L("MMPW1"); u("MMPW", a="AT", b="MR", k=2, alu="SUB", d="AT", bus="WRL", at="result", sp="LISTNX")
L("MMPL"); u("MMPL1", cond="LE", t="MMPE")
L("MMPL1"); u(a="AT", b="MR", k=2, alu="SUB", d="AT", bus="WRL", at="result")
u("MMPL", a="AT", b="MR", k=2, alu="SUB", d="AT", bus="WRH", at="result", sp="LISTNX")
L("MMPE"); u("FIN", b="AT", d="AY", bus="PF")
L("MMIW"); u("MMIW1", cond="LE", t="MMIE")
L("MMIW1"); u(a="AT", bus="RD")
u(a="AT", k=2, alu="ADD", d="AT")
u("MMIW", b="DB", mod="w", d="MR", sp="LISTNX")
L("MMIL"); u("MMIL1", cond="LE", t="MMIE")
L("MMIL1"); u(a="AT", bus="RD")
u(a="AT", k=2, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="MR", sz="H")
u(a="AT", k=4, alu="ADD", d="AT")
u("MMIL", b="DB", d="MR", sz="W", sp="LISTNX")
L("MMIE"); u("PFF", a="AT", bus="RD", cond="PI", t="MMPE")
L("MPOW"); u(a="AY", b="IRC", mod="w", alu="ADD", d="AT", bus="PF")
u(b="DX", d="T")
L("MPO2"); u(a="AT", b="T", bus="WRB1")
u("PFF", a="AT", b="T", k=2, alu="ADD", bus="WRL", at="result")
L("MPOL"); u(a="AY", b="IRC", mod="w", alu="ADD", d="AT", bus="PF")
u(b="DX", alu="SWAP", d="T")
u(a="AT", b="T", bus="WRB1")
u(a="AT", b="T", k=2, alu="ADD", bus="WRL", at="result")
u(b="DX", d="T")
u("MPO2", a="AT", k=4, alu="ADD", d="AT")
L("MPIW"); u(a="AY", b="IRC", mod="w", alu="ADD", d="AT", bus="PF")
u(a="AT", bus="RD")
u(a="AT", k=2, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="T", sz="B1")
u(b="DB", d="T", sz="B")
u("FIN", b="T", d="DX", sz="W", bus="PF")
L("MPIL"); u(a="AY", b="IRC", mod="w", alu="ADD", d="AT", bus="PF")
u(a="AT", bus="RD")
u(a="AT", k=2, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="T", sz="B1")
u(a="AT", k=4, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="T", sz="B")
u(b="T", alu="SWAP", d="T")
u(a="AT", k=6, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="T", sz="B1")
u(b="DB", d="T", sz="B")
u("FIN", b="T", d="DX", bus="PF")

# ---- SR, USP and others
L("SRR"); u("I2F", b="SR", d="DY", sz="W", bus="PF")
L("SRM"); u("WS", b="SR", d="S", bus="PF")
L("TOCCR"); u("REFP", b="S", sp="LDCCR", bus="I4")
L("TOSR"); u("REFP", b="S", sp="LDSR", bus="I4")
L("REFP"); u("PF2", a="PC", k=2, alu="SUB", d="PC")
L("ISR"); u(b="IRC", d="T", bus="PF")
u(b="SR", d="S")
u(a="S", b="T", alu="OP", d="S", sz="op", bus="I4")
u("REFP", b="S", sp="LDSR", bus="I4")
L("TOUSP"); u("FIN", b="AY", d="USP", bus="PF")
L("FRUSP"); u("FIN", b="USP", d="AY", bus="PF")
L("NOP"); u("FIN", bus="PF")
L("RESET"); u(k=32, sp="CNTLD")
L("RSTL"); u("RSTL", bus="I4", sp="RESET", cond="CNT1", t="PFF")
L("STOP"); u(b="IRC", sp="LDSR", bus="I4")
L("STOPPED"); u("STOPPED", cond="IRQ", t="STOPX")
L("STOPX"); u("IRQ", a="PC", k=4, alu="ADD", d="PC")
L("LINK"); u(b="IRC", mod="w", d="T", bus="PF")
u(b="AY", d="S")
u(a="SP", k=4, alu="SUB", d="SP")
u(a="SP", b="S", bus="WRH")
u(a="SP", b="S", k=2, alu="ADD", bus="WRL", at="result")
u(b="SP", d="AY")
u("PFF", a="SP", b="T", alu="ADD", d="SP")
L("UNLK"); u(a="AY", bus="RD")
u(a="AY", k=2, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="S", sz="H")
u(a="AY", k=4, alu="ADD", d="SP")
u(b="DB", d="S", sz="W")
u("FIN", b="S", d="AY", bus="PF")

# ---- Branches and returns
L("BCCB"); u("BNB", a="PC", k=2, alu="SUB", d="AT", cond="CC", t="BTB")
L("BTB"); u("JMP", a="AT", b="IR", mod="b", alu="ADD", d="AT", bus="I2")
L("BNB"); u("PFF", bus="I4")
L("BCCW"); u("BNW", a="PC", k=2, alu="SUB", d="AT", cond="CC", t="BTW")
L("BTW"); u("JMP", a="AT", b="IRC", mod="w", alu="ADD", d="AT", bus="I2", wait=0)
L("BNW"); u("PF2", bus="I4")
L("BSRB"); u(a="PC", k=2, alu="SUB", d="T", bus="I2")
u("BSR2", a="T", b="IR", mod="b", alu="ADD", d="AT")
L("BSRW"); u(a="PC", k=2, alu="SUB", d="AT", bus="I2")
u(a="AT", b="IRC", mod="w", alu="ADD", d="AT", wait=0)
u("BSR2", a="PC", alu="PASSA", d="T")
L("BSR2"); u(a="SP", k=4, alu="SUB", d="SP")
u(a="SP", b="T", bus="WRH")
u("JMP", a="SP", b="T", k=2, alu="ADD", bus="WRL", at="result")
L("DBCC"); u("DBF", a="PC", k=2, alu="SUB", d="AT", cond="CC", t="BNW")
L("DBF"); u(a="AT", b="IRC", mod="w", alu="ADD", d="AT", bus="I2", wait=0)
u(a="DY", k=1, alu="SUB", d="DY", sz="W")
u("JMP", cond="TC", t="DBX")
L("DBX"); u("PF2", a="AT", bus="RPF")
L("RTS"); u(a="SP", bus="RD")
u(a="SP", k=2, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="AT", sz="H")
u(a="SP", k=4, alu="ADD", d="SP")
u("JMP", b="DB", d="AT", sz="W")
for name, load in (("RTE", "LDSR"), ("RTR", "LDCCR")):
    L(name); u(a="SP", bus="RD")
    u(a="SP", k=2, alu="ADD", bus="RD", at="result")
    u(b="DB", old=1, d="S")
    u(a="SP", k=4, alu="ADD", bus="RD", at="result")
    u(b="DB", old=1, d="AT", sz="H")
    u(a="SP", k=6, alu="ADD", d="SP")
    u(b="S", sp=load)
    u("JMP", b="DB", d="AT", sz="W")

# ---- Exceptions. AT: the PC to save, T: the vector's address
for name, vector in (("ILL", 4), ("PRIV", 8), ("LINEA", 10), ("LINEF", 11)):
    L(name); u(a="PC", k=4, alu="SUB", d="AT", bus="I4")
    u("EXC", k=vector * 4, d="T")
L("TRAP"); u(a="PC", k=2, alu="SUB", d="AT", bus="I4")
u("EXC", b="TVEC", d="T")
L("TRAPV"); u("FIN", bus="PF", cond="VF", t="TRV2")
L("TRV2"); u(a="PC", k=4, alu="SUB", d="AT")
u("EXC", k=28, d="T")
L("DIVZ"); u(k=0, sz="W", f=1)
u(bus="PF")
u(a="PC", k=4, alu="SUB", d="AT")
u("EXC", k=20, d="T")
L("CHK"); u(a="DX", b="S", alu="SUB", sz="W", bus="I4")
u("CHKG", cond="TLT", t="CHKL")
L("CHKG"); u("CHKT", cond="TZ", t="CHKS")
L("CHKL"); u("CHKT", cond="TN", t="CHKS")                       # below, but the difference overflowed: Dx < 0
L("CHKS"); u(b="DX", sz="W", f=1)                               # not above: below zero?
u("CHKO", cond="TN", t="CHKN")
L("CHKO"); u("PFF", bus="I2")
L("CHKN"); u("CHKX", bus="I2")
L("CHKT"); u(b="DX", sz="W", f=1)
L("CHKX"); u(a="PC", k=2, alu="SUB", d="AT", bus="I4")
u("EXC", k=24, d="T")
L("EXC"); u(b="SR", d="S", sp="SETS")
u(a="SP", k=2, alu="SUB", d="SP")
u(a="SP", b="AT", bus="WRL")
L("EXC2"); u(a="SP", k=4, alu="SUB", d="SP")
u(a="SP", b="S", bus="WRL")
u(a="SP", b="AT", k=2, alu="ADD", bus="WRH", at="result")
L("VECT"); u(a="T", bus="RD")
u(a="T", k=2, alu="ADD", bus="RD", at="result")
u(b="DB", old=1, d="AT", sz="H")
u(b="DB", d="AT", sz="W")
L("JMPX"); u(a="AT", bus="RPF")
u(a="AT", k=2, alu="ADD", d="PC")
u("PFF", bus="I2")
L("IRQ"); u(a="PC", k=4, alu="SUB", d="AT", bus="I2")
u(b="SR", d="S", sp="SETS", bus="I4")
u(a="SP", k=2, alu="SUB", d="SP")
u(a="SP", b="AT", bus="WRL")
u(bus="IACK", sp="IMASK")
u(b="LVEC", d="T")
u("EXC2", bus="I4")
L("AERR"); u(b="MAR", d="U", bus="I4")
u(a="PC", k=2, alu="SUB", d="AT", bus="I4")
u(b="AST", d="T")
u(b="SR", d="S", sp="SETS")
u(a="SP", k=2, alu="SUB", d="SP")
u(a="SP", b="AT", bus="WRL")
u(a="SP", k=4, alu="SUB", d="SP")
u(a="SP", b="S", bus="WRL")
u(a="SP", b="AT", k=2, alu="ADD", bus="WRH", at="result")
u(a="SP", b="IR", k=2, alu="SUB", bus="WRL", at="result")
u(a="SP", b="U", k=4, alu="SUB", bus="WRL", at="result")
u(a="SP", k=8, alu="SUB", d="SP")
u(a="SP", b="T", bus="WRL")
u(a="SP", b="U", k=2, alu="ADD", bus="WRH", at="result")
u("VECT", k=12, d="T")
L("RESTART"); u(k=0, bus="RD", sp="SETS")                       # power-on: SSP and PC from 0
u(k=2, bus="RD", at="result")
u(b="DB", old=1, d="SP", sz="H")
u(b="DB", d="SP", sz="W")
u("VECT", k=4, d="T")

# ---- Placing: a condition's two ways are an even address and the one after, copied there if need be
SIZE_ = 512
code, single, pairs, todo = {}, {}, {}, []
for i in range(12):
    for base, name in ((0, f"EA{i}"), (16, f"AD{i}"), (32, f"JP{i}")):
        code[base + i] = labels.get(name, labels["ILL"])
        if name in labels: single[labels[name]] = base + i
todo = list(code)
ENTRY = ("TI TDX TQ BITD BITI SHQ LIST ALD CMPD ALR CMPIR CMPIM ALM ADQA ADDA CMPA CMPMW CMPML XMW XML XR BCDR UNR NBCDR "
         "UNM TST TASR TASM SCCR SCCM EXTW EXTL SWAP MOVEQ EXGD EXGA EXGM BTR BMR BCR BTM BTI BTRD BTID BTMD BMM SHR SHM MULU MULS DIVU "
         "DIVS MVD MVA MV2W MV2L MV3W MV3L MV4W MV4L MV5 MV6 MV7 MV8 LEA LEAX PEA PEAX PEAA MMOW MMOL MMPW MMPL MMIW MMIL "
         "MPOW MPOL MPIW MPIL SRR SRM TOCCR TOSR ISR TOUSP FRUSP NOP RESET STOP STOPPED LINK UNLK BCCB BCCW BSRB BSRW DBCC RTS "
         "RTE RTR ILL PRIV LINEA LINEF TRAP TRAPV CHK IRQ AERR RESTART JMP JSR JSRA FIN").split()


def free(pair):
    n = 48 if not pair else 48
    while n in code or (pair and (n % 2 or n + 1 in code)): n += 1
    if n >= SIZE_: raise SystemExit("microcode is full")
    return n


def place(i):
    if i not in single:
        single[i] = n = free(False)
        code[n] = i
        todo.append(n)
    return single[i]


def target(i, name): return i + 1 if name is None else labels[name]


reach, stack = set(), [labels[n] for n in ENTRY] + list(code.values())
while stack:
    i = stack.pop()
    if i in reach: continue
    reach.add(i)
    word, go, cond, t = steps[i]
    if cond: stack += [target(i, go), labels[t]]
    elif go not in SEQ: stack.append(target(i, go))
for i in sorted(reach):                                         # pairs first: their copies serve the others too
    word, go, cond, t = steps[i]
    if cond:
        p = (target(i, go), labels[t])
        if p not in pairs:
            pairs[p] = n = free(True)
            for k in (0, 1):
                code[n + k] = p[k]
                single.setdefault(p[k], n + k)
for name in ENTRY: place(labels[name])
rom, done = {}, False
while not done:
    done = True
    for n, i in list(code.items()):
        if n in rom: continue
        done = False
        word, go, cond, t = steps[i]
        where = pairs[target(i, go), labels[t]] if cond else 0 if go in SEQ else place(target(i, go))
        rom[n] = word | where << WIDTH

unused = [n for n, i in labels.items() if i not in reach]
width = WIDTH + 9
OUT.mkdir(exist_ok=True)
with open(OUT / "ucode.hex", "w", newline="\n") as f:
    for n in range(SIZE_): f.write(f"{rom.get(n, rom[single[labels['ILL']]]):0{(width + 3) // 4}x}\n")
with open(OUT / "ucode.vh", "w", newline="\n") as f:
    f.write("// Made by tools/m68k_ucode.py: do not edit\n")
    f.write(f"localparam UW = {width};\n")
    for name in ENTRY: f.write(f"localparam [8:0] U_{name} = 9'd{single[labels[name]]};\n")
    for table, prefix in ((ALU, "A"), (COND, "C"), (SP, "P"), (BUS, "B"), (REG, "R")):
        for name, v in table.items():
            if name: f.write(f"localparam [4:0] {prefix}_{name} = 5'd{v};\n")
print(f"{len(reach)} steps, {len(rom)} of {SIZE_} words, {width} bits; not used: {unused}")
