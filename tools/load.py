"""Load a bitstream into the Tang Nano 20K's SRAM through FTDI's own driver.

  python tools/load.py                 # only read the chip's ID and status
  python tools/load.py build/x.fs      # load it: lasts until power-off
  python tools/load.py --flash build/x.fs   # into the flash: starts by itself from then on
  python tools/load.py --save flash.bin     # the whole flash into a file (--restore puts one back)

openFPGALoader wants the board's USB interface 0 on WinUSB (Zadig). This uses
ftd2xx.dll instead, so the driver Windows picks by itself will do.
"""
import ctypes
import sys
import time

IDCODE_GW2A18 = 0x0000081B

NOOP, ERASE_SRAM, XFER_DONE, READ_IDCODE = 0x02, 0x05, 0x09, 0x11
INIT_ADDR, CONFIG_ENABLE, XFER_WRITE = 0x12, 0x15, 0x17
CONFIG_DISABLE, READ_STATUS = 0x3A, 0x41
SPI_MODE, RELOAD = 0x16, 0x3C

ST_CRC_ERROR, ST_BAD_COMMAND, ST_ID_FAIL, ST_TIMEOUT = 1, 2, 4, 8
ST_ERASED, ST_EDIT_MODE, ST_DONE = 1 << 5, 1 << 7, 1 << 13


MIRROR = bytes(int(f"{i:08b}"[::-1], 2) for i in range(256))


class Jtag:
    """JTAG over the FT2232's MPSSE; idles in Run-Test/Idle."""

    def __init__(self):
        self.d = ctypes.WinDLL("ftd2xx.dll")
        self.h = ctypes.c_void_p()
        n = ctypes.c_ulong()
        self.ok(self.d.FT_CreateDeviceInfoList(ctypes.byref(n)))
        found = []
        for i in range(n.value):
            fl, ty, vid, loc = (ctypes.c_ulong() for _ in range(4))
            ser, desc = ctypes.create_string_buffer(16), ctypes.create_string_buffer(64)
            hh = ctypes.c_void_p()
            self.ok(self.d.FT_GetDeviceInfoDetail(
                i, *map(ctypes.byref, (fl, ty, vid, loc)), ser, desc, ctypes.byref(hh)))
            if vid.value == 0x04036010 and ser.value.endswith(b"A"):
                found.append((i, ser.value.decode(), desc.value.decode()))
        if len(found) != 1:
            sys.exit(f"expected one FT2232 interface A, found {found}")
        self.name = found[0]
        self.ok(self.d.FT_Open(found[0][0], ctypes.byref(self.h)))
        self.ok(self.d.FT_ResetDevice(self.h))
        self.ok(self.d.FT_SetTimeouts(self.h, 3000, 3000))
        self.ok(self.d.FT_SetLatencyTimer(self.h, 2))
        self.ok(self.d.FT_SetBitMode(self.h, 0, 0))
        self.ok(self.d.FT_SetBitMode(self.h, 0x0B, 2))      # MPSSE
        time.sleep(0.05)
        self.ok(self.d.FT_Purge(self.h, 3))
        # 60 MHz / ((4 + 1) * 2) = 6 MHz; TCK, TDI low, TMS high
        self.write(bytes([0x8A, 0x97, 0x8D, 0x85, 0x86, 4, 0, 0x80, 0x08, 0x0B]))
        self.tms(0b011111, 6)                               # reset, then idle

    @staticmethod
    def ok(status):
        if status:
            sys.exit(f"FTDI error {status} (is another program using the board?)")

    def write(self, data):
        done = ctypes.c_ulong()
        self.ok(self.d.FT_Write(self.h, data, len(data), ctypes.byref(done)))
        if done.value != len(data):
            sys.exit(f"USB write stopped at {done.value} of {len(data)} bytes")

    def read(self, n):
        buf, got = ctypes.create_string_buffer(n), ctypes.c_ulong()
        self.ok(self.d.FT_Read(self.h, buf, n, ctypes.byref(got)))
        if got.value != n:
            sys.exit(f"no answer over JTAG ({got.value} of {n} bytes)")
        return buf.raw

    def tms(self, bits, n):
        self.write(bytes([0x4B, n - 1, bits]))

    def idle(self, clocks):
        self.write(bytes([0x4B, 6, 0]) * (clocks // 7 + 1))

    def command(self, ir):
        self.tms(0b0011, 4)                                 # to Shift-IR
        self.write(bytes([0x1B, 6, ir, 0x4B, 2, 0b011 | (ir & 0x80)]))
        self.idle(8)

    def read32(self, ir):
        self.command(ir)
        self.tms(0b001, 3)                                  # to Shift-DR
        self.write(bytes([0x28, 3, 0, 0x87]))
        value = int.from_bytes(self.read(4), "little")
        self.tms(0b011, 3)
        return value

    def shift(self, data):
        """All of data into DR, the first byte's bit 0 first."""
        self.tms(0b001, 3)
        body, last = data[:-1], data[-1]
        for i in range(0, len(body), 4096):
            part = body[i:i + 4096]
            self.write(bytes([0x19, (len(part) - 1) & 255, (len(part) - 1) >> 8]) + part)
        self.write(bytes([0x1B, 6, last, 0x4B, 2, 0b011 | (last & 0x80)]))

    def spi(self, out, n=0):
        """To the flash chip, through the FPGA (which must be erased): out, then n bytes back."""
        self.command(SPI_MODE)
        self.tms(0b010101, 6)                               # to Shift-DR by way of Exit2-DR
        data = out.translate(MIRROR) + bytes(n + 2 if n else 0)
        body, last, back = data[:-1], data[-1], bytearray()
        for i in range(0, len(body), 2048):
            part = body[i:i + 2048]
            self.write(bytes([0x39 if n else 0x19, (len(part) - 1) & 255, (len(part) - 1) >> 8]) + part + (b"\x87" if n else b""))
            if n: back += self.read(len(part))
        self.write(bytes([0x1B, 6, last, 0x4B, 2, 0b011 | (last & 0x80)]))
        # what comes back is a bit late
        return ((int.from_bytes(back, "little") >> 1).to_bytes(len(back), "little")[len(out):len(out) + n]).translate(MIRROR)

    def close(self):
        self.d.FT_SetBitMode(self.h, 0, 0)
        self.d.FT_Close(self.h)


def wait(jtag, bit, what):
    end = time.time() + 2
    while not (status := jtag.read32(READ_STATUS)) & bit:
        if time.time() > end:
            sys.exit(f"timed out: {what}, status {status:08x}")


def bitstream(path):
    """The file's bits, left to right, the first in bit 7"""
    with open(path) as f:
        bits = "".join(s.strip() for s in f if not s.startswith("//"))
    bits += "1" * (-len(bits) % 8)
    return int(bits, 2).to_bytes(len(bits) // 8, "big")


def erase(jtag):
    jtag.command(CONFIG_ENABLE)
    wait(jtag, ST_EDIT_MODE, "enabling configuration")
    jtag.command(ERASE_SRAM)
    jtag.command(NOOP)
    time.sleep(0.01)
    wait(jtag, ST_ERASED, "erasing")
    for c in (XFER_DONE, NOOP, CONFIG_DISABLE, NOOP):
        jtag.command(c)


def flash_ready(jtag, what, seconds):
    end = time.time() + seconds
    while jtag.spi(b"\x05", 1)[0] & 1:
        if time.time() > end:
            sys.exit(f"the flash does not finish: {what}")


def flash_open(jtag):
    """The size of the flash chip, in bytes. The design that runs stops."""
    erase(jtag)
    if jtag.read32(READ_STATUS) & ST_DONE:
        sys.exit("the FPGA was not erased: nothing done")
    jtag.spi(b"\xab")                                       # wake up
    time.sleep(0.001)
    ident = jtag.spi(b"\x9f", 3)
    if ident != jtag.spi(b"\x9f", 3) or ident[0] in (0, 255) or not 20 <= ident[2] <= 24:
        sys.exit(f"no flash chip known: {ident.hex()}")
    status = jtag.spi(b"\x05", 1)[0]
    print(f"flash chip {ident.hex()}, {1 << ident[2] - 20} MB, status {status:02x}")
    return 1 << ident[2], status


def flash_read(jtag, at, n):
    return b"".join(jtag.spi(b"\x03" + a.to_bytes(3, "big"), min(65536, at + n - a)) for a in range(at, at + n, 65536))


def flash_write(jtag, data):
    size, status = flash_open(jtag)
    if len(data) > size:
        sys.exit("too long for the flash: nothing done")
    if status & 0x7C:
        sys.exit("the flash is write protected: nothing done")
    for at in range(0, len(data), 65536):
        jtag.spi(b"\x06")
        jtag.spi(b"\xd8" + at.to_bytes(3, "big"))
        flash_ready(jtag, "erasing", 5)
    for at in range(0, len(data), 256):
        page = data[at:at + 256]
        if page.strip(b"\xff"):
            jtag.spi(b"\x06")
            jtag.spi(b"\x02" + at.to_bytes(3, "big") + page)
            flash_ready(jtag, "writing", 1)
    back = flash_read(jtag, 0, len(data))
    if back != data:
        sys.exit(f"WRONG: {sum(a != b for a, b in zip(back, data))} bytes of the flash differ")
    print(f"flash: {len(data)} bytes written and read back the same")


def restart(jtag):
    """From the flash, as when switched on"""
    jtag.command(RELOAD)
    jtag.command(NOOP)
    end = time.time() + 10
    while not (status := jtag.read32(READ_STATUS)) & ST_DONE and time.time() < end:
        time.sleep(0.1)
    print(f"started from the flash: {'yes' if status & ST_DONE else 'NO'}, status {status:08x}")


def load(jtag, path):
    data = bitstream(path).translate(MIRROR)                # the MPSSE sends bit 0 first
    erase(jtag)
    jtag.command(CONFIG_ENABLE)
    wait(jtag, ST_EDIT_MODE, "enabling configuration")
    jtag.command(INIT_ADDR)
    jtag.command(XFER_WRITE)
    jtag.shift(data)
    jtag.idle(100)
    for c in (CONFIG_DISABLE, NOOP):
        jtag.command(c)
    time.sleep(0.05)
    status = jtag.read32(READ_STATUS)
    bad = status & (ST_CRC_ERROR | ST_BAD_COMMAND | ST_ID_FAIL | ST_TIMEOUT)
    if bad or not status & ST_DONE:
        sys.exit(f"load failed, status {status:08x}")
    print(f"loaded {len(data)} bytes, status {status:08x}")


def main():
    jtag = Jtag()
    try:
        idcode = jtag.read32(READ_IDCODE)
        print(f"{jtag.name[2]} {jtag.name[1]}: ID {idcode:08x}, "
              f"status {jtag.read32(READ_STATUS):08x}")
        if idcode != IDCODE_GW2A18:
            sys.exit("not a GW2A-18: nothing done")
        if len(sys.argv) == 3 and sys.argv[1] == "--save":
            data = flash_read(jtag, 0, flash_open(jtag)[0])
            with open(sys.argv[2], "xb") as f:              # never over another
                f.write(data)
            print(f"saved {len(data)} bytes")
            restart(jtag)
        elif len(sys.argv) == 3 and sys.argv[1] in ("--flash", "--restore"):
            if sys.argv[1] == "--flash":
                data = bitstream(sys.argv[2])
            else:
                with open(sys.argv[2], "rb") as f:
                    data = f.read()
            flash_write(jtag, data)
            restart(jtag)
        elif len(sys.argv) == 2 and not sys.argv[1].startswith("-"):
            load(jtag, sys.argv[1])
        elif len(sys.argv) > 1:
            sys.exit(__doc__)
    finally:
        jtag.close()


main()
