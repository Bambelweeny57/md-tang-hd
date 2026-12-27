"""Reads the symbols tb.v wrote as a TV would, and checks them. Written from the
HDMI rules, not from hdmi_tx.v: decode.py <file> <h_total> <v_total>"""
import sys

path, HT, VT = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
CTL = {0b1101010100: 0, 0b0010101011: 1, 0b0101010100: 2, 0b1010101011: 3}
TERC = [int(s, 2) for s in """1010011100 1001100011 1011100100 1011100010 0101110001 0100011110
 0110001110 0100111100 1011001100 0100111001 0110011100 1011000110 1010001110 1001110001 0101100011
 1011000011""".split()]
TERC = {s: i for i, s in enumerate(TERC)}
VG, DG = (0b1011001100, 0b0100110011, 0b1011001100), 0b0100110011


def die(text):
    sys.exit(f"FAIL {path}: {text}")


def tmds(q):
    d = q & 255 ^ (255 if q >> 9 else 0)
    x = d ^ (d << 1) & 255
    return x if q >> 8 & 1 else x ^ 254


def divides(bits):
    """Codeword, first bit sent = highest power, over x^8 + x^7 + x^6 + 1"""
    rem = 0
    for bit in bits:
        rem = rem << 1 | bit
        if rem & 256:
            rem ^= 0b111000001
    return rem == 0


def value(bits):
    return sum(b << i for i, b in enumerate(bits))


sym, rgb, sent = [], [], []
for line in open(path):
    if line[0] == "A":
        sent.append((int(line[1:5], 16), int(line[5:9], 16)))
    else:
        sym.append(
            (int(line[0:3], 16), int(line[3:6], 16), int(line[6:9], 16)))
        rgb.append(int(line[9:15], 16))

n, i = len(sym), 0
runs, packets, sync, ctl = [], [], [None] * n, 0
while i < n:
    s = sym[i]
    if all(q in CTL for q in s):
        sync[i] = CTL[s[0]]
        ctl += 1
        i += 1
        continue
    if ctl < 12 and i > 1000:
        die(f"only {ctl} control symbols before {i}")
    pre = [tuple(CTL.get(q) for q in t[1:]) for t in sym[max(0, i - 8):i]]
    if s == VG and sym[i + 1] == VG:
        if i > 1000 and pre != [(1, 0)] * 8: die(f"video preamble at {i}: {pre}")
        i += 2
        start = i
        while i < n and not all(q in CTL for q in sym[i]):
            i += 1
        runs.append((start, i - start))
    elif s[1] == s[2] == DG:
        if pre != [(1, 1)] * 8: die(f"island preamble at {i}: {pre}")
        for k in (0, 1):
            if TERC.get(sym[i + k][0], 0) >> 2 != 3: die(f"island guard at {i}")
            sync[i + k] = TERC[sym[i + k][0]] & 3
        i += 2
        first = True
        while i + 32 < n and not (sym[i][1] == DG == sym[i][2]):
            head, subs = [], [[], [], [], []]
            for j in range(32):
                if any(q not in TERC for q in sym[i + j]): die(f"not TERC4 at {i + j}")
                a, b, c = (TERC[q] for q in sym[i + j])
                sync[i + j] = a & 3
                if a >> 3 != (0 if first else 1): die(f"start bit at {i + j}")
                first = False
                head.append(a >> 2 & 1)
                for k in range(4):
                    subs[k] += [b >> k & 1, c >> k & 1]
            if not divides(head) or not all(map(divides, subs)): die(f"check bits at {i}")
            packets.append((i, value(head[:24]), [value(p[:56]) for p in subs]))
            i += 32
        if i + 32 >= n: break
        for k in (0, 1):
            if sym[i + k][1:] != (DG, DG) or TERC.get(sym[i + k][0], 0) >> 2 != 3: die(f"end guard at {i}")
            sync[i + k] = TERC[sym[i + k][0]] & 3
        i += 2
    else:
        if i > 1000: die(f"unknown symbols at {i}: {s}")
        i += 1                                   # the dump starts inside a line
    ctl = 0

# Picture: every line whole, a frame apart, and the colours that went in
runs = [r for r in runs if r[0] + 720 <= n and r[0] > 1000]
if any(k != 720 for _, k in runs): die("a line is not 720 pixels")
gaps = {b[0] - a[0] for a, b in zip(runs, runs[1:])}
if gaps != {HT, HT * (VT - 479)}: die(f"line spacing {gaps}")
def line_fits(p, d):
    return all(tuple(map(tmds, sym[p + k])) ==
               (rgb[p + k - d] & 255, rgb[p + k - d] >> 8 & 255, rgb[p + k - d] >> 16) for k in range(720))


delay = [d for d in range(8) if all(line_fits(p, d) for p, _ in runs)]
if len(delay) != 1: die(f"colours wrong, delays that fit: {delay}")

# Syncs (both low when active)
seen = [(i, s) for i, s in enumerate(sync) if s is not None]
falls = [b[0] for a, b in zip(seen, seen[1:]) if a[1] & 1 and not b[1] & 1 and b[0] == a[0] + 1]
if {b - a for a, b in zip(falls, falls[1:])} != {HT}: die("hsync spacing")
vf = [b[0] for a, b in zip(seen, seen[1:]) if a[1] & 2 and not b[1] & 2 and b[0] == a[0] + 1]
if not vf or any(v not in falls for v in vf): die("vsync does not start with hsync")

# Packets
kinds, got, acr, frame = {}, [], [], None
for at, h, sub in packets:
    kind = h & 255
    kinds[kind] = kinds.get(kind, 0) + 1
    if kind == 1:
        acr.append(at)
        for s in sub:
            b = s.to_bytes(7, "little")
            if (b[1] << 16 | b[2] << 8 | b[3], b[4] << 16 | b[5] << 8 | b[6]) != (27000, 6144): die("N, CTS")
    elif kind == 2:
        for k in range(4):
            if h >> 8 >> k & 1:
                s = sub[k]
                for part, cub in ((s & 0xFFFFFF, s >> 48 & 15), (s >> 24 & 0xFFFFFF, s >> 52)):
                    if (bin(part).count("1") + bin(cub).count("1")) % 2: die("sample parity")
                start = h >> 20 >> k & 1
                frame = 0 if start else None if frame is None else frame + 1
                if frame is not None and (frame > 191 or (frame == 0) != bool(start)): die("block of 192")
                got.append((s >> 8 & 0xFFFF, s >> 32 & 0xFFFF))
    elif kind in (0x82, 0x84):
        size = h >> 16 & 31
        body = b"".join(s.to_bytes(7, "little") for s in sub)
        if sum(h.to_bytes(3, "little")) + sum(body[:size + 1]) & 255: die(f"infoframe {kind:x} checksum")
if any(not k in kinds for k in (1, 2, 0x82, 0x84)): die(f"packets missing: {kinds}")
where = [k for k in range(len(sent) - len(got) + 1) if sent[k:k + len(got)] == got]
if not where: die("samples lost or changed")
if abs((acr[-1] - acr[0]) / (len(acr) - 1) - 27000) > 200: die("clock packets not every ms")
print(f"PASS {path}: {len(runs)} lines, frame {HT} x {VT}, {len(got)} samples all as sent, packets "
      + ", ".join(f"{k:02x}: {v}" for k, v in sorted(kinds.items())))
