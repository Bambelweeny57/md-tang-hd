"""Print what the board sends over USB serial.

  listen.py COM17 [seconds] [text [times]]

Stops after the seconds (default 5), or once text has come in that many times.
Run it with --drain first to throw away what an earlier design left behind.
"""
import sys
import time

import serial

args = [a for a in sys.argv[1:] if a != "--drain"]
limit = float(args[1]) if len(args) > 1 else 5
text = args[2] if len(args) > 2 else None
times = int(args[3]) if len(args) > 3 else 1

with serial.Serial(args[0], 115200, timeout=0.1) as port:
    if "--drain" in sys.argv:
        port.reset_input_buffer()
        end = time.time() + 1
        while time.time() < end and port.read(65536):
            pass
        sys.exit()
    end, seen = time.time() + limit, ""
    while time.time() < end:
        new = port.read(max(1, port.in_waiting)).decode("ascii", "replace").replace("\r", "")
        sys.stdout.write(new)
        sys.stdout.flush()
        seen += new
        if text and seen.count(text) >= times:
            break
    else:
        if text:
            sys.exit(f"\n'{text}' did not come {times} times in {limit:g} s")
