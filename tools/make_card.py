"""A FAT32 card as a file, for tests: files lie in pieces all over it, folders too."""
import random
import struct


def make(path, tree, per_cluster=8, partition=2048, clusters=9000):
    """tree: {name: bytes or another tree}"""
    rnd = random.Random(1)
    fat_size = (clusters + 2) * 4 // 512 + 1
    reserved = 32
    data = partition + reserved + 2 * fat_size
    free = list(range(3, clusters + 2))
    rnd.shuffle(free)
    fat = {0: 0x0ffffff8, 1: 0x0fffffff}
    image = bytearray((data + clusters * per_cluster) * 512)
    size = per_cluster * 512

    def take():
        while (c := free.pop()) not in store.left: pass
        store.left.discard(c)
        return c

    def store(blob, first=None):
        n = max(1, -(-len(blob) // size))
        chain = [first] if first else [take()]
        while len(chain) < n:                       # runs of a few clusters
            at = chain[-1] + 1
            if rnd.random() < 0.8 and at in store.left: chain.append(at); store.left.discard(at)
            else: chain.append(take())
        for a, b in zip(chain, chain[1:] + [0x0fffffff]): fat[a] = b | 0x30000000      # the upper bits mean nothing
        for i, c in enumerate(chain):
            at = (data + (c - 2) * per_cluster) * 512
            image[at:at + size] = blob[i * size:(i + 1) * size].ljust(size, b"\0")
        return chain[0]
    store.left = set(free)

    def folder(tree, first=None):
        out, n = bytearray(), 0
        items = list(tree.items())
        rnd.shuffle(items)
        if first: out += b"TESTCARD   \x08" + bytes(20)
        else: out += b".          \x10" + bytes(20) + b"..         \x10" + bytes(20)
        for name, what in items:
            n += 1
            is_dir = isinstance(what, dict)
            at = folder(what) if is_dir else store(what)
            stem, _, ext = name.rpartition(".") if "." in name and not is_dir else (name, "", "")
            plain = name == name.upper() and len(stem) <= 8 and len(ext) <= 3 and " " not in name and not (name.startswith("."))
            short = stem.ljust(8)[:8] + ext.ljust(3) if plain else (stem.upper().replace(" ", "").replace(".", "")[:4] + f"~{n}").ljust(8)[:8] + ext.upper().ljust(3)[:3]
            short = short.encode("latin1", "replace")
            if n % 5 == 0: out += b"\xe5" + short[1:] + b"\x20" + bytes(20)                # one that was deleted
            if not plain:
                check = 0
                for c in short: check = ((check & 1) << 7) + (check >> 1) + c & 255
                units = name.encode("utf-16-le")
                units += b"\0\0" if len(units) % 26 else b""
                units = units.ljust(-(-len(units) // 26) * 26, b"\xff")
                parts = [units[i:i + 26] for i in range(0, len(units), 26)]
                for i in range(len(parts), 0, -1):
                    p = parts[i - 1]
                    out += bytes([i | (0x40 if i == len(parts) else 0)]) + p[:10] + b"\x0f\0" + bytes([check]) + p[10:22] + b"\0\0" + p[22:]
            out += short + bytes([0x10 if is_dir else 0x20]) + bytes(8) + struct.pack("<HHHHI", at >> 16, 0, 0, at & 0xffff, 0 if is_dir else len(what))
        return store(bytes(out) + bytes(32), first)
    store.left.discard(2)
    folder(tree, 2)
    boot = bytearray(512)
    boot[0:11] = b"\xeb\x58\x90MSDOS5.0"
    struct.pack_into("<HBHBHHBHHHII", boot, 11, 512, per_cluster, reserved, 2, 0, 0, 0xf8, 0, 63, 255, partition, reserved + 2 * fat_size + clusters * per_cluster)
    struct.pack_into("<IHHIHH", boot, 36, fat_size, 0, 0, 2, 1, 6)
    boot[82:90] = b"FAT32   "
    boot[510:] = b"\x55\xaa"
    image[partition * 512:partition * 512 + 512] = boot
    table = bytearray(fat_size * 512)
    for c, v in fat.items(): struct.pack_into("<I", table, 4 * c, v & 0xffffffff)
    for i in range(2):
        at = (partition + reserved + i * fat_size) * 512
        image[at:at + len(table)] = table
    if partition:
        image[0x1be:0x1ce] = bytes([0, 0, 0, 0, 0x0c, 0, 0, 0]) + struct.pack("<II", partition, len(image) // 512 - partition)
        image[510:512] = b"\x55\xaa"
    with open(path, "wb") as f: f.write(image)
