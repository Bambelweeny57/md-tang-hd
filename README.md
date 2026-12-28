# md-tang-hd

**A Mega Drive for the TV, on a Sipeed Tang Nano 20K: HDMI picture and sound, two 9 pin joypad ports, games from microSD.** It runs: a menu lists the games on the card and starts them. Buttons come from joypads on a breadboard (below) or from the PC (`tools/play.py`).

The console's chips are to be written from scratch in Verilog. The handheld version, on an ESP32-P4, is [md-touch4](https://github.com/Bambelweeny57/md-touch4).

No games are included.

## Breadboard: two joypads and a menu switch

> **Pads get 3.3 V, never 5 V.** The Tang's pins cannot take 5 V, and a pad on 5 V sends 5 V back. The Tang has a **5V** pin at the USB end: leave it empty.
>
> Tested in simulation only so far: no pad has been wired up yet.

You need two 9 pin D connectors **with pins (male)**, as on the console, a push button, and wire.

**Finding the pins.** Hold the Tang with its chips towards you and the USB socket at the top. *L8* is the 8th pin down on the left, *R5* the 5th down on the right; each side has 20. The Tang number is the one in Sipeed's [pin diagram](https://wiki.sipeed.com/hardware/en/tang/tang-nano-20k/nano-20k.html). The connectors usually have tiny numbers moulded beside their pins. Looking at the pins of a male connector, long row at the top, they are 1 2 3 4 5 from the left, then 6 7 8 9 below. **From the back, where you solder, it is mirrored: 1 is on the right.**

### Pad 1: all on the left side

| Connector pin | What it is | Tang number | Where |
|:---:|---|:---:|:---:|
| 1 | Up | 27 | L8 |
| 2 | Down | 28 | L9 |
| 3 | Left | 25 | L10 |
| 7 | Select (from the Tang) | 26 | L11 |
| 4 | Right | 29 | L12 |
| 6 | B / A | 30 | L13 |
| 9 | C / Start | 31 | L14 |
| 5 | Power, **3.3 V** | 3V3 | L19 |
| 8 | Ground | GND | L20 |

### Pad 2: three on the left, the rest on the right

| Connector pin | What it is | Tang number | Where |
|:---:|---|:---:|:---:|
| 1 | Up | 73 | L1 |
| 2 | Down | 74 | L2 |
| 3 | Left | 77 | L5 |
| 4 | Right | 42 | R5 |
| 6 | B / A | 41 | R6 |
| 9 | C / Start | 48 | R10 |
| 8 | Ground | GND | R15 |
| 5 | Power, **3.3 V** | 3V3 | R16 |
| 7 | Select (from the Tang) | 72 | R17 |

### Menu switch

| Switch | Tang number | Where |
|---|:---:|:---:|
| One side | 71 | R18 |
| Other side | GND | R15 |

A push button that connects while it is pressed. No resistor needed. The Tang's own S2 button does the same job.

### Leave these empty

- **R1 (5V)**: see above.
- **L3 (75)**: something on the board holds it low.
- **L4 (85) and R4 (80)**: they belong to the SD card.
- Nothing may be plugged into the Tang's flat display connector: it shares many of these pins.

### Before switching on

1. Wire it with the USB **and** HDMI cables unplugged, and no pads in the connectors.
2. With a meter, check that pin 5 of each connector is joined to 3V3 (L19, R16) and **not** to 5V (R1).
3. Check that 3V3 and GND are not joined together, and that no two neighbouring connector pins are.
4. Switch on without pads first: the menu should come up as before. If not, unplug it and look again.
5. Switch off, plug in one pad, switch on. In the menu: up and down move, left and right jump a page, A or START plays, B goes back. The menu listens to pad 1 only.

Sega's own pads have a 74HC157 inside, which is made for 2 to 6 V, so 3.3 V should be enough. A copy with another chip may not work on it. That needs level shifters, **not** 5 V.

## Licence

MIT, see [LICENSE](LICENSE). Mega Drive is a trademark of Sega, who have nothing to do with this project.
