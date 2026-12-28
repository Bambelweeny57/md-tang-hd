# md-tang-hd - working notes for Claude

A **Mega Drive in an FPGA** for the TV: **Sipeed Tang Nano 20K**, HDMI with sound, games from its microSD slot, and a carrier board with
two 9 pin D joypad ports. Set up 2026-12-29; so far only tests (see Results). The handheld is a separate project: `../md-touch4`.
General preferences, machines and workflow (branch + compare link, commit only when asked, tell before flashing): `~/.claude/CLAUDE.md`.

The user's rules (2026-12-29): **write it all ourselves**; other cores and docs only for reference. Games are never committed.

The user's Tang Nano 20K is for this project: they said to run free on it, so loading and flashing it needs no asking (still say so when
it happens). It is connected to the laptop by USB and to a TV by HDMI. The microSD card in it is the one from the handheld, with the user's
games and saves (`games/`, `.srm`, `md-touch4.cfg`): **only read it**, until the user agrees to more.

## Will it fit? Not known: this comes first
- Tang Nano 20K (Sipeed's wiki): GW2AR-LV18QN88C8/I7, 20736 LUT4, 15552 flip-flops, 46 block RAMs (828 Kbit), 48 multipliers 18x18, 2 PLLs,
  8 MB SDRAM in the package (32 bits wide), MS5351 clock chip, 27 MHz crystal, MAX98357A amplifier.
- No Mega Drive for this board was found. nand2mario's MDTang (from Genesis-MiSTer) lists only boards of 59904 LUTs and more (Mega 60K,
  138K). Their SNESTang does run on the Nano 20K. fpgagen once ran on Altera's DE1 (about 18750 logic elements), later versions no longer fit.
- Memory: work RAM 64 KB + VRAM 64 KB alone are more than all block RAM. Idea: VRAM in block RAM (32 of the 46), work RAM and the
  game in SDRAM. A 4 MB game fits.

## Order of work: a small test for each risk, stop and tell the user if one fails
1. Tools: blinky, then the in-package SDRAM, with yosys / nextpnr-himbaechel (chipdb GW2A-18C is installed; SDRAM pins untested). Else Gowin EDA.
2. HDMI picture **with sound**: `../zx-tang-hd/fpga/common/hdmi_out.v` is plain DVI, so data islands and audio packets are to be written.
   Picture twice its size in 480p, locked to the console's 59.92 Hz without a frame buffer: does the user's TV take 524 lines?
3. Size: 68000 alone, synthesised, then VDP, then YM2612. Aim: 68000 6000, VDP 5000, FM 3000, Z80 2500, the rest 2500 LUTs (guesses).
4. The machine in Verilator on the PC, against `md-touch4`'s emulator: same games, same pictures. Then the board.
5. microSD and a list of games: a menu program of our own for the 68000 itself, which saves a second processor.
6. Carrier board in KiCad.

## Results so far (2026-12-28, by the PC's clock)
- Tools: yosys / nextpnr / gowin_pack work for this board. `tools/build.sh <design> [--load]`, about 15 s for a small design; variants with
  `DEFINES=... VARIANT=...` can be built side by side. Loading is by our own `tools/load.py` (FTDI's ftd2xx.dll, driver as Windows
  installs it): no Zadig. `tools/load.py --flash build/console.fs` writes the flash, reads it back and restarts from it (20 s). `tools/listen.py COM17` reads the design's serial output (pin 69).
- SDRAM (`fpga/common/sdram.v`, `fpga/sdram`): all 8 MB good at 54 and 108 MHz, CL2, 8 clocks per word. Clock from the PLL's CLKOUTP, phase
  steps of 22.5 degrees, word taken 3 clocks after RD (LATE = 1). Good phases: 54 MHz 5 to F and 0; 108 MHz only A, B, C (about 1.7 ns).
  B at both, held for 48 and 32 passes without an error. The window can move with place and route: sweep again in the real design.
  The port names O_sdram_* / IO_sdram_dq are what makes nextpnr find the pins: nothing in the .cst.
- HDMI (`fpga/common/hdmi_tx.v`, `hdmi_phy.v`, `fpga/hdmi`): with sound, 860 x 524 (59.92 Hz) and 858 x 525, S1 switches. Checked in
  simulation by `tools/test_hdmi.sh`. The HDMI pins need TLVDS_OBUF and LVDS25 here (ELVDS_OBUF on the 9K). On the user's TV 860 x 524 works,
  picture and sound both good (user, 2026-12-27), so no frame buffer is needed. 858 x 525 on the TV: not reported.
- 68000 (`fpga/m68k`, our own; microcode by `tools/m68k_ucode.py`): on the board with its small test program (`fpga/cpu`,
  `tools/cpu_program.py`) nextpnr counts 2452 of 20736 LUT4 (aim was 6000), 3 block RAMs (2 microcode, 1 the program), 1 multiplier;
  57.9 MHz, wanted 54: little to spare, look again when the chip fills up. Microcode: 498 of 512 words, so nearly full.
  `tools/test_m68k.py`: 127 of 127 SingleStepTests files, results and the time and order of every bus cycle, at 7 clocks a 68000 clock.
  Same illegal opcodes as md-touch4's core (all 65536). STOP, a level 6 interrupt and RTE work on the board.
  Not done: trace, exact address error frames (35787 of 55606 differ, not looked into further), level 7 as an edge. Interrupts are looked at
  in the last clock of an instruction; the Mega Drive's longer interrupt acknowledge and TAS without its write are for the bus around it.
- VDP (`fpga/vdp`, our own): `vdp.v` ports, FIFO, DMA, counters, interrupts; `vdp_draw.v` the picture. VRAM in block RAM (32), CRAM and VSRAM
  in LUT RAM. At most 2058 of a line's 3440 clocks seen for drawing. `tools/test_vdp.py`: games in md-touch4's emulator, all they do to the
  VDP repeated on ours, memories and pixels compared; `-r 6`: nonsense instead, which finds what games do not.
  All games, 600 frames each: 378 of 378 games the same; 158 million pixels; a line takes 2055 clocks at most.
  Not compared yet: FIFO and slot timing, status values, HV counter, interrupt times, DMA with a slow bus, PAL.
- 68000 + VDP + HDMI together (`fpga/mini`, demo by `tools/mini_program.py`, simulated by `tools/test_mini.py`): 5850 LUT4, 2006 flip-flops,
  40 of 46 block RAMs, 56 to 60 MHz (wanted 54). Runs on the board; the checksums it sends of all pixels are the simulation's (frames 16 to 128).
  The demo repeats after 512 frames, so F0200 and F0400 are alike but F0100 is not: all alike means it stands still. Seen moving on the TV by the user (2026-12-27).
  It found a fault that SingleStepTests cannot (they never reset): the 68000 read its first vector as a byte, so the stack was wrong.
  54 MHz and the HDMI clock come from the one crystal: 2 HDMI lines = 1 VDP line, `sync` of `hdmi_tx.v` starts them together.
  The VDP is about 1800 of those LUTs. Block RAM is the scarce thing: without the demo's 4 there are 10 left for FM, Z80 RAM, menu and SD.
- YM2612 (`fpga/fm`, our own; tables by `tools/fm_rom.py`): one calculator, 42 clocks for each of 24 operators, one sample in 1008 clocks.
  About 1050 LUT4 and 350 ALU, 1 block RAM, 2 multipliers (allowed: 3000 LUTs). `tools/test_fm.py` against md-touch4's `fm.c`, sample by
  sample: `-r 12` nonsense, `-n 30 -f 240` games (30 of 30 the same, 6.4 million samples, 8 minutes; not all games tried).
  Not done: CSM, test register, busy flag, the first DACs' step around zero. `fpga/common/mix48.v` adds the PSG and makes 48 kHz: 1125 clocks
  a sample, the mean of what passed.
- Z80 (`fpga/z80`, our own; microcode by `tools/z80_ucode.py`, 406 of 512 steps): about 1100 LUT4, 1 block RAM. `tools/test_z80.py -t`: 1604 of
  1604 SingleStepTests files (from zx-touch7), with T-states and the order of bus cycles; `-r 6`: random, with interrupts, against md-touch4's.
  `zbus.v`: its 8 KB (4 block RAMs), bank register, window, BUSREQ and reset. The window and reads by the 68000 are not tested yet.
  Its interrupt stays on for a line, as said of the console: a shorter handler is entered twice. md-touch4 takes it once a frame.
- PSG (`fpga/psg`): about 190 LUT4. `tools/test_psg.py`: the same as md-touch4's `psg.c` for 1.2 million samples.
- All of it together (`fpga/mini`, the Z80 drums on the PSG): 9470 LUT4 of 20736, 3581 flip-flops, 58 to 60 MHz, **46 of 46 block RAMs**: 42 for
  the machine and 4 for the demo. So 4 are left for the menu, SD card and the way to the SDRAM. More is to be had from the SDRAM only.
- With the YM2612 alone `fpga/mini` plays a tune: about 7800 LUT4, 41 block RAMs (4 are the demo's), 60 MHz. Board and simulation send the same checksums
  of picture and sound. `tools/test_mini.py` runs with two reset lengths: nothing may go on counting through reset.
  Heard and seen on the TV by the user. `SEED=2 tools/build.sh mini` tries another placement.
- The whole machine (`fpga/machine`: `machine.v` buses, pads, cartridge, battery memory; `eeprom.v` serial memory), one memory port of 16 bits.
  `tools/test_machine.py` plays games on it and in md-touch4's emulator and looks for each picture there. `-k 1500`: the emulator plays
  1500 frames alone and our machine goes on from its state: the way to test many games (simulating is about 2 frames a second each).
  `-l 3420`: the emulator's line length, tells timing from faults. `WHERE=1`: where pictures differ. `TRACE=n`: the VDP's copying.
  12 frames from frame 1500, all 378 games: 362 alike. With `-l 3420` 7 of the other 16 are alike too. Left, not explained: After Burner 2, Bubsy
  (one line), Holyfield (one line), Bart's Nightmare, WWF WrestleMania, fx_hilight-shadow (one line), and three SGDK programs that show counters.
  The VDP test finds no difference in the first six at the same frames: it is when things happen, not the drawing.
  From switching on only about 30 games were tried, 80 to 90 frames. No sound in these runs unless `-s`. PAL and games over 4 MB: not looked at apart.
  Memory of 14 clocks or less after `as` costs the 68000 nothing; the SDRAM manages that, but for a few cycles after the VDP's copying.
- The write that starts a copy has to end though the VDP has the bus by then, or it is done twice (Bubsy).
- On the board (`fpga/console`): 10286 LUT4, 4058 flip-flops, 42 of 46 block RAMs, 55.2 MHz (wanted 54: little to spare). Runs: Sonic's title and
  its demo of Green Hill Zone, seen through the capture card (2026-12-28), sound comes too. `tools/play.py COM20 game.md` sends a game over
  serial at 2 Mbaud (512 KB in 3.4 s), `tools/play.py COM20 --keys` holds the buttons from the PC's keyboard.
- The board's USB chip (BL616) hung for good at the first byte written to its serial port, until the user updated its firmware from 2023030621
  to 2025030317 (2026-12-28, BLDevCube). Since then the ports are COM19 (JTAG side) and **COM20 (serial)**, not COM17.
- microSD pins (Sipeed's nestang.cst): clk 83, cmd 82, dat0 84, dat1 85, dat2 80, dat3 81.
- SD card and menu (`fpga/console`: `console.v` puts it together, `boot.v` the card's hardware, `menu.s` the program for the 68000, made into
  `menu.hex` by `tools/menu.py` with our assembler `tools/asm68k.py`). FAT32 only, reads only: a `.srm` is loaded, not written back.
  Works with the user's real card (2026-12-28): 512 KB in 2.5 s, 2 MB in 5.2 s, 4 MB in 8.8 s; two games read back from memory are the same as the files.
  Pier Solar (8 MB) does not fit in memory: the menu says so. S2 brings the menu back (not tried by hand yet; `M` over serial does the same).
  `tools/test_menu.py [names]`: card made by `tools/make_card.py`, old and new kind, bad blocks, saves, PAL; about 4 minutes for all.
  Whole console: 10917 LUT4, 4210 flip-flops, 46 of 46 block RAMs, 57.8 MHz. The menu takes 4.7 of its 8 KB. No block RAM is left.
  List: 14 lines 12 points apart, every other one on plane B. Not done: the whole name when it is longer than 38 letters.
- The console is in the board's flash since 2026-12-28 and starts from it (restarted over JTAG; a real power-on is for the user to report).
  What was there before: `C:/Users/jon/Downloads/tang-nano-20k-usb-firmware/flash-before-md-tang-hd.bin`; `tools/load.py --restore` puts it back.
- Reading much over serial (`R`): in pieces of 4 KB, or Windows loses bytes.
- Building `console` took 6 minutes while a test run kept the PC busy: not both at once.
- The user's HDMI capture card ("USB3 Video", "Digital Audio Interface (USB3 Digital Audio)") passes the board's picture on to the TV and takes
  860 x 524: record with ffmpeg's dshow (`pip install --target` imageio-ffmpeg in the scratch folder). Only the card, never webcam or microphone.
- yosys: "incompatible mix of lookahead" is a single bit chosen by a variable (`high[c] <= ...`): write `high <= high ^ (1 << c)`.
- yosys: no `final`, `expect` as names, one `output reg x = 1` per line, declare before use for iverilog.

## Carrier board (ideas)
- First on the user's breadboard (their offer, 2026-12-28): two 9 pin D connectors and a switch for the menu. Idea: pads on 3.3 V, so without
  level shifters (never 5 V: the FPGA's pins do not take it). The wire list is in README.md; not wired yet.
  `console.v` reads the pads, together with the PC's buttons (a pad of the PC's is only there once one of its buttons was used), and the menu
  switch or S2 after 5 ms. `tools/test_menu.py pads "pads pc" switch` tests it with a pad's chip in simulation. In the flash since 2026-12-28.
  With pads: 10814 LUT4, 57.9 MHz. Pads with six buttons: not looked at.
- Header pins measured with weak pulls up and down (2026-12-28, HDMI running): free 25, 27 to 31, 41, 42, 48, 73, 74, 77. Held high 26, 49, 52, 53, 71,
  72, 76, 86; held low 75. SNESTang drives 26 and 72 and reads 71 on this board; 76 and 86 are not known, so not used.
- Two DE-9 plugs (male, as on the console), 7 signals each. The pads run on 5 V and the FPGA's pins are not 5 V tolerant: 74LVC245s at
  3.3 V for the 12 inputs, as in zx-tang-hd; a 74HCT part at 5 V to drive the two TH lines.
- Pin budget to be checked first: header pins are shared with the LCD connector and other parts on the board. Get Sipeed's schematic.

## What to reuse
- `../md-touch4`: C code cannot run here, but it is the model to check against: `components/megadrive`, its tests, and the timing notes
  in its CLAUDE.md (H interrupt on line 0, late irq, write FIFO, A11100). SingleStepTests for the 68000 can drive the Verilog too.
- `../zx-tang-hd`: toolchain use, `tools/build.sh`, TMDS encoder, font, splash, and the KiCad scripts (`hardware/kicad`).
