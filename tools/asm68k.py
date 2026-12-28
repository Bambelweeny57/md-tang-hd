"""A small 68000 assembler, for programs of our own.

  python tools/asm68k.py in.s out.hex words      out.hex: words of 16 bits for $readmemh

Motorola's way of writing. Labels end with a colon, those that begin with a dot belong to the label before.
name = value; org, even, dc.b/w/l, ds.b/w/l. Branches become short by themselves. Addresses are written
short (.w) when they can be; a comment begins with ; or a * in the first column.
"""
import re
import sys
from pathlib import Path

CC = {c: i for i, c in enumerate("t f hi ls cc cs ne eq vc vs pl mi ge lt gt le".split())} | {"hs": 4, "lo": 5, "ra": 0, "sr": 1}
SIZE = {"b": 0, "w": 1, "l": 2}
REG = {f"d{i}": i for i in range(8)} | {f"a{i}": 8 + i for i in range(8)} | {"sp": 15}


class Wrong(Exception): pass


class Asm:
    def __init__(self, text):
        self.lines = text.splitlines()
        self.names, self.short = {}, {}
        for self.turn in range(30):
            old, small = dict(self.names), dict(self.short)
            self.out, self.pc, self.owner = {}, 0, ""
            self.unknown = set()
            for self.n, line in enumerate(self.lines, 1):
                try: self.line(line)
                except (Wrong, KeyError, ValueError, SyntaxError, TypeError) as e: sys.exit(f"line {self.n}: {line.strip()}: {type(e).__name__} {e}")
            if old == self.names and small == self.short: break
        else: sys.exit("does not settle")
        if self.unknown: sys.exit(f"unknown: {', '.join(sorted(self.unknown))}")

    # ---- values
    def value(self, s, guess=0):
        s = re.sub(r"'(.)'", lambda m: str(ord(m[1])), s.strip())
        s = re.sub(r"\$([0-9a-fA-F]+)", r"0x\1", s)
        s = re.sub(r"%([01]+)", r"0b\1", s)

        def name(m):
            k = m[0]
            if k.startswith("."): k = self.owner + k
            if k == "*": return str(self.pc)
            if k not in self.names:
                self.unknown.add(k)
                return str(guess)
            return str(self.names[k])
        s = re.sub(r"(?<![\w.])[.A-Za-z_][\w.]*", name, s)
        return int(eval(s.replace("/", "//"), {"__builtins__": {}}))

    def w(self, *words):
        for v in words:
            if not -0x8000 <= v <= 0xffff: raise Wrong(f"{v:x} does not fit")
            self.out[self.pc] = v >> 8 & 255
            self.out[self.pc + 1] = v & 255
            self.pc += 2

    # ---- operands: (mode, register, extension words)
    def ea(self, s, size, at):
        """at: where its extension words begin"""
        s = s.strip()
        low = s.lower()
        if low in REG: return REG[low] >> 3, REG[low] & 7, []
        if m := re.fullmatch(r"\((a\d|sp)\)(\+?)", low): return 3 if m[2] else 2, REG[m[1]] & 7, []
        if m := re.fullmatch(r"-\((a\d|sp)\)", low): return 4, REG[m[1]] & 7, []
        if s[0] == "#":
            v = self.value(s[1:])
            if size == 2: return 7, 4, [v >> 16 & 0xffff, v & 0xffff]
            lim = 0x100 if size == 0 else 0x10000
            if not -lim // 2 <= v < lim: raise Wrong(f"{v:x} does not fit")
            return 7, 4, [v & lim - 1]
        if m := re.fullmatch(r"(.*)\((a\d|sp|pc)(?:,\s*([ad]\d)(?:\.([wl]))?)?\)", s, re.I):
            base, index = m[2].lower(), m[3]
            v = self.value(m[1] or "0", at if base == "pc" else 0)
            if base == "pc": v -= at
            if index:
                if not -128 <= v < 128: raise Wrong("too far")
                r = REG[index.lower()]
                ext = [r << 12 | ((m[4] or "w").lower() == "l") << 11 | v & 255]
            else:
                if not -32768 <= v < 32768: raise Wrong("too far")
                ext = [v & 0xffff]
            if base == "pc": return 7, 3 if index else 2, ext
            return 6 if index else 5, REG[base] & 7, ext
        v = self.value(s) & 0xffffffff
        if v < 0x8000 or v >= 0xffff8000 or (0xff8000 <= v < 0x1000000): return 7, 0, [v & 0xffff]
        return 7, 1, [v >> 16, v & 0xffff]

    @staticmethod
    def split(s):
        parts, depth, quote, cur = [], 0, False, ""
        for ch in s:
            if ch in "\"'": quote = not quote
            if not quote:
                depth += (ch == "(") - (ch == ")")
                if ch == "," and not depth:
                    parts.append(cur)
                    cur = ""
                    continue
            cur += ch
        return [p.strip() for p in parts + [cur]] if s.strip() else []

    # ---- a line
    def line(self, line):
        if line.startswith("*"): return
        line = re.sub(r"""("[^"]*"|'.')|;.*""", lambda m: m[1] or "", line).rstrip()
        if m := re.match(r"(\.?\w+):", line):
            k = m[1]
            if k.startswith("."): k = self.owner + k
            else: self.owner = k
            self.names[k] = self.pc
            line = line[m.end():]
        line = line.strip()
        if not line: return
        if m := re.fullmatch(r"(\w+)\s*=\s*(.*)", line): self.names[m[1]] = self.value(m[2]); return
        op, _, rest = line.partition(" ")
        op, _, sz = op.lower().partition(".")
        a = self.split(rest)
        if op == "org": self.pc = self.value(a[0]); return
        if op == "even": self.pc += self.pc & 1; return
        if op == "ds": self.pc += self.value(a[0]) << SIZE[sz]; return
        if op == "dc":
            for x in a:
                if x[0] == '"': data = x[1:-1].encode("latin1")
                else:
                    n = 1 << SIZE[sz]
                    data = (self.value(x) & (1 << 8 * n) - 1).to_bytes(n, "big")
                for b in data: self.out[self.pc] = b; self.pc += 1
            return
        if self.pc & 1: raise Wrong("odd address")
        self.instruction(op, sz, a)

    def one(self, code, s, size):
        m, r, ext = self.ea(s, size, self.pc + 2)
        self.w(code | m << 3 | r, *ext)

    def immediate(self, code, imm, dest, size):
        v = self.ea(imm, size, 0)[2]
        m, r, ext = self.ea(dest, size, 0)
        self.w(code | size << 6 | m << 3 | r, *v, *ext)

    def instruction(self, op, sz, a):
        size = SIZE.get(sz, 1)
        reg = [REG.get(x.lower(), -1) for x in a]
        is_d = [0 <= r < 8 for r in reg]
        is_a = [r >= 8 for r in reg]
        simple = {"nop": 0x4e71, "rts": 0x4e75, "rte": 0x4e73, "reset": 0x4e70}
        if op in simple: self.w(simple[op]); return
        if op == "stop": self.w(0x4e72, self.value(a[0][1:])); return
        if op[0] == "b" and op[1:] in CC:
            to = self.value(a[0], self.pc)
            d = to - (self.pc + 2)
            key = self.n
            if self.turn and self.short.get(key, True) and -128 <= d < 128 and d: self.short[key] = True
            else: self.short[key] = False if self.turn else True
            if self.short[key] and self.turn: self.w(0x6000 | CC[op[1:]] << 8 | d & 255)
            else: self.w(0x6000 | CC[op[1:]] << 8, d if -32768 <= d < 32768 else 0)
            return
        if op[:2] == "db" and (op[2:] in CC):
            self.w(0x50c8 | CC[op[2:]] << 8 | reg[0] if op != "dbra" else 0x51c8 | reg[0], self.value(a[1], self.pc) - (self.pc + 2)); return
        if op[0] == "s" and op[1:] in CC and op not in ("sr",): self.one(0x50c0 | CC[op[1:]] << 8, a[0], 0); return
        if op == "moveq":
            v = self.value(a[0][1:])
            if not -128 <= v < 256: raise Wrong("does not fit")
            self.w(0x7000 | reg[1] << 9 | v & 255); return
        if op in ("move", "movea"):
            if a[1].lower() == "sr": self.one(0x46c0, a[0], 1); return
            if a[0].lower() == "sr": self.one(0x40c0, a[1], 1); return
            m, r, ext = self.ea(a[0], size, self.pc + 2)
            m2, r2, ext2 = self.ea(a[1], size, self.pc + 2 + 2 * len(ext))
            self.w({0: 1, 1: 3, 2: 2}[size] << 12 | r2 << 9 | m2 << 6 | m << 3 | r, *ext, *ext2); return
        if op == "movem":
            to_mem = not re.fullmatch(r"(-?\(.*|.*\(.*|\$.*)", a[0])
            regs, mem = (a[0], a[1]) if to_mem else (a[1], a[0])
            mask = 0
            for part in regs.lower().split("/"):
                x, _, y = part.partition("-")
                for i in range(REG[x], REG[y or x] + 1): mask |= 1 << i
            m, r, ext = self.ea(mem, size, self.pc + 4)
            if m == 4: mask = int(f"{mask:016b}"[::-1], 2)
            self.w((0x4880 if to_mem else 0x4c80) | (size == 2) << 6 | m << 3 | r, mask, *ext); return
        if op == "lea": self.one(0x41c0 | (reg[1] & 7) << 9, a[0], 2); return
        if op in ("jmp", "jsr", "pea"): self.one({"jmp": 0x4ec0, "jsr": 0x4e80, "pea": 0x4840}[op], a[0], 2); return
        if op in ("clr", "tst", "not", "neg"): self.one({"clr": 0x4200, "tst": 0x4a00, "not": 0x4600, "neg": 0x4400}[op] | size << 6, a[0], size); return
        if op == "swap": self.w(0x4840 | reg[0]); return
        if op == "ext": self.w(0x4880 | (size == 2) << 6 | reg[0]); return
        if op == "exg":
            x, y = reg
            if x > 7 and y < 8: x, y = y, x
            self.w((0xc188 if y > 7 and x < 8 else 0xc148 if x > 7 else 0xc140) | (x & 7) << 9 | y & 7); return
        if op in ("addq", "subq"):
            v = self.value(a[0][1:], 1)
            if not 1 <= v <= 8: raise Wrong("does not fit")
            self.one((0x5100 if op == "subq" else 0x5000) | (v & 7) << 9 | size << 6, a[1], size); return
        if op in ("mulu", "divu", "muls", "divs"):
            self.one({"mulu": 0xc0c0, "muls": 0xc1c0, "divu": 0x80c0, "divs": 0x81c0}[op] | reg[1] << 9, a[0], 1); return
        if op in ("btst", "bchg", "bclr", "bset"):
            k = ("btst", "bchg", "bclr", "bset").index(op) << 6
            if is_d[0]: self.one(0x0100 | reg[0] << 9 | k, a[1], 0); return
            m, r, ext = self.ea(a[1], 0, 0)
            self.w(0x0800 | k | m << 3 | r, self.value(a[0][1:]), *ext); return
        if op[:2] in ("as", "ls", "ro") and op[-1] in "lr" and op[:-1] in ("as", "ls", "ro"):
            kind = ("as", "ls", "rox", "ro").index(op[:-1])
            left = op[-1] == "l"
            if len(a) == 1: a, reg, is_d = ["#1", a[0]], [-1, reg[0]], [False, True]
            count = reg[0] if is_d[0] else self.value(a[0][1:]) & 7
            self.w(0xe000 | count << 9 | left << 8 | size << 6 | is_d[0] << 5 | kind << 3 | reg[1]); return
        table = {"or": (0x8000, 0x0000), "and": (0xc000, 0x0200), "sub": (0x9000, 0x0400), "add": (0xd000, 0x0600), "eor": (0xb100, 0x0a00), "cmp": (0xb000, 0x0c00)}
        base = op[:-1] if op[-1] in "ia" and op[:-1] in table else op
        if base in table:
            code, imm = table[base]
            if is_a[1]: self.one((code & 0xf000) | (reg[1] & 7) << 9 | (0x1c0 if size == 2 else 0xc0), a[0], size); return
            if a[0][0] == "#" and (not is_d[1] or base == "eor"): self.immediate(imm, a[0], a[1], size); return
            if base == "eor": self.one(0xb100 | reg[0] << 9 | size << 6, a[1], size); return
            if base == "cmp" and a[0].endswith("+") and a[1].endswith("+"):
                x, y = (self.ea(s, size, 0)[1] for s in a)
                self.w(0xb108 | y << 9 | size << 6 | x); return
            if is_d[1]: self.one(code | reg[1] << 9 | size << 6, a[0], size); return
            if is_d[0] and base != "cmp": self.one(code | 0x100 | reg[0] << 9 | size << 6, a[1], size); return
        raise Wrong("unknown instruction")


if __name__ == "__main__":
    words = int(sys.argv[3])
    asm = Asm(Path(sys.argv[1]).read_text(encoding="utf8"))
    top = max(asm.out) + 1
    if top > 2 * words: sys.exit(f"too long: {top} bytes of {2 * words}")
    data = bytes(asm.out.get(i, 0) for i in range(2 * words))
    text = "\n".join(f"{data[i] << 8 | data[i + 1]:04x}" for i in range(0, len(data), 2)) + "\n"
    Path(sys.argv[2]).write_text(text)
    print(f"{top} of {2 * words} bytes")
