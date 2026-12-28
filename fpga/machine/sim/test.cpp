// Plays a game on the Verilog machine and in md-touch4's emulator, and looks for each picture of
// the first among those of the second that were made about then:
//   test rom skip frames window out.ppm fin [frame:buttons:length ...]
// skip: the emulator plays so many frames alone, and the machine goes on from its state (0: from switching on).
// fin: the 68000's microcode step that ends an instruction.
// The two are not the same to the clock, so a game may show a picture a frame sooner or later.
// out.ppm: the last picture, ours on the left, the emulator's nearest on the right.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
#include "Vmachine.h"
#include "Vmachine___024root.h"
#include "verilated.h"
double sc_time_stamp() { return 0; }
extern "C" {
#include "md.h"
void sound_timers(int *ra, int *ta, int *tb, int *tc, int *flags, int *na, int *nb);
uint32_t eeprom_wires(int *scl, int *sda, int *out);
}
struct picture { int w, h; uint64_t hash; std::vector<uint16_t> px; };

static uint64_t hash_of(const uint16_t *p, int w, int h)
{
    uint64_t v = w * 1000 + h;
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) v = (v ^ p[y * MD_W + x]) * 0x100000001b3ull;
    return v;
}
static long distance(const picture &a, const picture &b)
{
    if (a.w != b.w || a.h != b.h) return 1000000;
    long n = 0;
    for (int y = 0; y < a.h; y++)
        for (int x = 0; x < a.w; x++) n += a.px[y * MD_W + x] != b.px[y * MD_W + x];
    return n;
}

static uint16_t ram[0x8000], vram[0x8000], frame[MD_W * MD_H], mem[0x400000];
static uint8_t zram[0x2000], sram[0x10000];
static Vmachine *t;
#define R(x) t->rootp->machine__DOT__##x

static int pads(int n, int argc, char **argv)
{
    int v = 0, at, buttons, len;
    // START now and then, so that more than the title is seen
    if (argc < 8) return n % 200 > 190 ? PAD_START : n > 500 && n % 40 < 20 ? PAD_RIGHT | PAD_B : 0;
    for (int i = 7; i < argc; i++)
        if (sscanf(argv[i], "%d:%i:%d", &at, &buttons, &len) == 3 && n >= at && n < at + len) v |= buttons;
    return v;
}
static int pad_lines(int pad, bool th)              // a three button pad
{
    const int up = ~pad;
    return th ? 0x40 | (up & 0x3f) : (up >> 2 & 0x30) | (up & 3);
}

// ---- Take over the emulator's state, at the end of a frame
#define V(x) R(video__DOT__##x)
#define S(x) R(sound__DOT__##x)
#define Z(x) R(sound__DOT__cpu__DOT__##x)
#define C(x) R(cpu__DOT__##x)

static void take_machine()                          // all but the CPUs. The VDP is one clock before line 0
{
    for (int i = 0; i < 0x8000; i++) mem[0x7e0000 / 2 + i] = ram[i];
    for (int i = 0; i < 0x10000; i += 2) mem[0x7f0000 / 2 + i / 2] = sram[i] << 8 | sram[i + 1];
    for (int i = 0; i < 0x4000; i++) {
        V(lane__BRA__0__KET____DOT__m__DOT__m)[i] = vram[2 * i] >> 8; V(lane__BRA__1__KET____DOT__m__DOT__m)[i] = vram[2 * i];
        V(lane__BRA__2__KET____DOT__m__DOT__m)[i] = vram[2 * i + 1] >> 8; V(lane__BRA__3__KET____DOT__m__DOT__m)[i] = vram[2 * i + 1];
    }
    for (int i = 0; i < 64; i++) {
        const int c = vdp.cram[i];
        V(cram)[i] = (c >> 9 & 7) << 6 | (c >> 5 & 7) << 3 | (c >> 1 & 7);
        V(vsram)[i] = vdp.vsram[i] & 0x7ff;
    }
    for (int i = 0; i < 24; i++) V(r)[i] = vdp.reg[i];
    V(vs_now) = (vdp.vsram[1] & 0x7ff) << 11 | (vdp.vsram[0] & 0x7ff);
    V(addr) = vdp.addr; V(code) = vdp.code; V(pending) = vdp.pending; V(fill) = vdp.fill;
    V(line) = md.lines - 1; V(hc) = LINE - 1; V(odd) = vdp.odd;
    V(hint_due) = vdp.hint_due; V(vflag) = V(virq) = vdp.vint_due;
    V(over) = vdp.status >> 6 & 1; V(hit) = vdp.status >> 5 & 1;
    for (int i = 0; i < 3; i++) { R(io_data)[i] = md.io_data[i]; R(io_ctrl)[i] = md.io_ctrl[i] & 127; }
    for (int i = 0; i < 8; i++) R(bank)[i] = md.bank[i] & 15;
    R(sram_on) = md.sram_on;
    int scl, sda, out;
    eeprom_wires(&scl, &sda, &out);
    R(serial__DOT__scl) = scl; R(serial__DOT__sda) = sda; R(serial__DOT__out) = out;
    int ra, ta, tb, tc, flags, na, nb;
    sound_timers(&ra, &ta, &tb, &tc, &flags, &na, &nb);
    R(music__DOT__ra) = ra; R(music__DOT__ta) = ta; R(music__DOT__tb) = tb; R(music__DOT__tc) = tc;
    R(music__DOT__flags) = flags; R(music__DOT__na) = na; R(music__DOT__nb) = nb;
}
static void take_z80()                              // at the end of one of its instructions
{
    const z80_t &z = md.z80;
    auto set = [](int n, int v) { Z(regs)[n] = v >> 8; Z(regs)[n + 1] = v; };
    for (int i = 0; i < 0x2000; i++) S(ram)[i] = zram[i];
    S(bank) = md.zbank >> 15;
    S(want) = S(mine) = md.zbusreq; S(run) = !md.zreset;
    Z(ba) = Z(bx) = 0;
    set(0, z.bc.w); set(2, z.de.w); set(4, z.hl.w); set(8, z.bc2.w); set(10, z.de2.w); set(12, z.hl2.w);
    Z(regs)[7] = z.af.b.h; Z(f) = z.af.b.l; Z(regs)[15] = z.af2.b.h; Z(regs)[14] = z.af2.b.l;
    set(16, z.ix.w); set(18, z.iy.w); set(20, z.sp.w); set(22, z.pc.w); set(24, z.wz.w);
    Z(regs)[28] = z.i; Z(regs)[29] = z80_get_r(&z);
    Z(iff1) = z.iff1; Z(iff2) = z.iff2; Z(im) = z.im; Z(q) = z.q != 0; Z(halt) = z.halted; Z(ei) = 0; Z(phase) = 0;
}
static uint32_t peek(uint32_t a) { return md_read16(a & 0xffffff); }
static void take_68000(int fin)                     // it is in the last clock of an instruction then, as in its own test
{
    m68k_t &c = md.cpu;
    const uint32_t pc = c.stopped ? c.pc - 4 : c.pc;    // a STOP is done again
    auto set = [](int i, uint32_t v) { C(r0)[i] = v; C(r1)[i] = v >> 8; C(r2)[i] = v >> 16; };
    for (int i = 0; i < 15; i++) set(i, c.r[i]);
    set(15, c.s ? c.other_sp : c.r[15]);
    set(16, c.s ? c.r[15] : c.other_sp);
    const uint32_t sr = m68k_sr(&c);
    C(fx) = sr >> 4 & 1; C(fn) = sr >> 3 & 1; C(fz) = sr >> 2 & 1; C(fv) = sr >> 1 & 1; C(fc) = sr & 1;
    C(s) = c.s || c.stopped; C(tr) = sr >> 15 & 1; C(im) = sr >> 8 & 7;
    C(pc) = pc + 4; C(irh) = peek(pc); C(irc) = peek(pc + 2);
    C(phase) = 0; C(busy) = 1; C(bc) = 2; C(as) = 0; C(we) = 0; C(prog) = 0; C(faulted) = 0; C(halted) = 0;
    memcpy(&C(uw), &C(rom)[fin], sizeof C(uw));
}

int main(int argc, char **argv)
{
    if (argc < 7) return 2;
    const int skip = atoi(argv[2]), frames = atoi(argv[3]), window = atoi(argv[4]), fin = atoi(argv[6]);
    FILE *f = fopen(argv[1], "rb");
    if (!f) return 2;
    uint8_t *rom = (uint8_t *)calloc(1, 8 << 20);
    const size_t size = md_prepare_rom(rom, fread(rom, 1, 8 << 20, f));
    fclose(f);
    if (!size || size > 0x7e0000) { printf("not a game\n"); return 0; }
    const md_memory_t m = { ram, vram, zram, sram };
    md_init(&m);
    md_insert((uint16_t *)rom, size, 0);
    md_sound_rate_set(59.9221, 48000);

    t = new Vmachine;
    memset(mem, 0xff, sizeof mem);
    memcpy(mem, rom, size);
    memset(mem + 0x7e0000 / 2, 0, 0x20000);
    t->pal = md.pal; t->abroad = md.version >> 7; t->big = size > 0x400000;
    t->sram = md.sram_from < md.sram_to && !md.eeprom; t->sram_first = md.sram_on && !md.eeprom;
    t->sram_from = md.sram_from >> 1; t->sram_to = md.sram_to >> 1;
    int e_scl, e_sda, e_out;
    t->ee = md.eeprom; t->ee_wires = eeprom_wires(&e_scl, &e_sda, &e_out);
    t->px_clk = 0; t->mem_ack = 0; t->reset = 1;

    auto clock = [] { t->clk = 0; t->eval(); t->clk = 1; t->eval(); };
    if (skip) {
        for (int n = 1; n <= skip; n++) { md.pad[0] = pads(n, argc, argv); md_frame(frame); }
        // Both CPUs have to be out of reset, and between two of their instructions: they do nothing for a while
        bool z_in = false, all = false;
        for (long n = 0, from = 0; ; n++) {
            if (n == 100) { t->reset = 0; S(run) = 1; }
            t->mem_ack = t->mem_req && !t->mem_ack;
            t->mem_q = 0x60fe;                      // a jump to itself
            t->clk = 0; t->eval();
            const bool z_ends = Z(fin);
            t->clk = 1; t->eval();
            if (n < 4000) continue;
            if (!z_in && z_ends && !Z(rd) && !Z(wr)) { take_z80(); z_in = true; }
            if (z_in && !all) { take_machine(); all = true; from = n; }
            if (all && n - from > md.cpu.t * 7 && !t->mem_req && !t->mem_ack && !R(c_as) && !R(mem_done)) { take_68000(fin); break; }
            if (n > 3000000) { printf("cannot take the state over\n"); return 3; }
        }
        t->mem_ack = 0;
        t->eval();
    }
    std::vector<picture> ref(1);
    for (int n = 1; n <= frames + window; n++) {
        md.pad[0] = pads(skip + n, argc, argv);
        md_frame(frame);
        ref.push_back({ md.width, md.height, hash_of(frame, md.width, md.height), { frame, frame + MD_W * MD_H } });
    }

    const int trace = getenv("TRACE") ? atoi(getenv("TRACE")) : 0;          // tells of the VDP's copying from this picture on
    static uint16_t rgb[2048];
    static const uint8_t level[15] = { 0, 29, 52, 70, 87, 101, 116, 130, 144, 158, 172, 187, 206, 228, 255 };
    for (int c = 0; c < 2048; c++) {
        int v[3];
        for (int k = 0; k < 3; k++) { const int s = c >> 3 * k & 7, l = c >> 9; v[k] = level[l == 0 || l == 3 ? s : l == 1 ? 2 * s : s + 7]; }
        rgb[c] = (v[0] >> 3) << 11 | (v[1] >> 2) << 5 | v[2] >> 3;
    }

    static uint16_t mine[MD_W * MD_H];
    int told = 0, n = 1, line = 0, wait = 0, blackout = 0, found = 0, drift = 0, w = 256, h = 224, pad = pads(skip + 1, argc, argv);
    long late = 0, wait_dma = 0, wait_win = 0, wait_dev = 0, cycles = 0, refresh = 0;
    std::vector<char> ok(frames + 2);
    picture last;
    for (long clk = 0; n <= frames; clk++) {
        if (clk == 100) t->reset = 0;
        // the SDRAM: 8 clocks for an access, and it is away for 8 now and then
        t->mem_ack = 0;
        if (++refresh == 400) { refresh = 0; blackout = 8; }
        if (t->mem_req) {
            if (wait) {
                if (--wait == 0) {
                    uint16_t &x = mem[t->mem_a];
                    if (t->mem_we) x = (t->mem_be & 2 ? t->mem_d & 0xff00 : x & 0xff00) | (t->mem_be & 1 ? t->mem_d & 0xff : x & 0xff);
                    t->mem_q = x;
                    t->mem_ack = 1;
                }
            } else if (!blackout) wait = 6;
        }
        if (blackout) blackout--;
        t->pad1 = pad_lines(pad, t->pad_th & 1);
        t->pad2 = pad_lines(0, t->pad_th & 2);
        t->clk = 0; t->eval();
        if (R(ce) && R(cpu__DOT__bc) == 2 && R(c_as)) {
            const bool ack = R(cpu__DOT__ack), memory = R(c_addr) < 0x200000 || R(c_addr) >= 0x700000;
            cycles += ack;
            (R(dma_bus) ? wait_dma : R(win) ? wait_win : memory ? late : wait_dev) += !ack;
        }
        if (t->o_we) {
            const int x = t->o_px >> 11, y = t->o_line;
            if (x < MD_W && y < MD_H) mine[y * MD_W + x] = rgb[t->o_px & 2047];
        }
        if (t->o_line != line) {
            line = t->o_line;
            if (line == 1 || line == 2) { w = t->h40 ? 320 : 256; h = t->v30 ? 240 : 224; }
            if (!line) {                            // a picture is done
                last = { w, h, hash_of(mine, w, h), { mine, mine + MD_W * MD_H } };
                for (int k = 0; k <= 2 * window && !ok[n]; k++) {
                    const int d = k & 1 ? -(k + 1) / 2 : k / 2, at = n + drift + d;
                    if (at >= 1 && at < (int)ref.size() && abs(at - n) <= window && ref[at].hash == last.hash) { ok[n] = 1; drift = at - n; found++; }
                }
                if (!ok[n] && told++ < 3 && getenv("WHERE")) {      // where it differs from the nearest
                    int b = n;
                    for (int at = n > window ? n - window : 1; at < (int)ref.size() && at <= n + window; at++)
                        if (distance(last, ref[at]) < distance(last, ref[b])) b = at;
                    int x0 = 999, x1 = 0, y0 = 999, y1 = 0;
                    for (int y = 0; y < h; y++)
                        for (int x = 0; x < w; x++)
                            if (last.px[y * MD_W + x] != ref[b].px[y * MD_W + x]) { x0 = x < x0 ? x : x0; x1 = x > x1 ? x : x1; y0 = y < y0 ? y : y0; y1 = y; }
                    printf("[%d: nearest %d, %ld pixels, x %d-%d y %d-%d] ", n, b, distance(last, ref[b]), x0, x1, y0, y1);
                }
                pad = pads(skip + ++n, argc, argv);
            }
        }
        t->clk = 1; t->eval();
        if (trace && n >= trace) {
            static int was;
            if (R(video__DOT__dma) && !was)
                fprintf(stderr, "frame %d line %d: dma %d, %d words from %06x to %04x code %x, regs 1: %02x 15: %02x, pc %06x\n", n, t->o_line, R(video__DOT__dma),
                        R(video__DOT__r)[19] | R(video__DOT__r)[20] << 8, (R(video__DOT__r)[21] | R(video__DOT__r)[22] << 8 | (R(video__DOT__r)[23] & 127) << 16) * 2,
                        R(video__DOT__addr), R(video__DOT__code), R(video__DOT__r)[1], R(video__DOT__r)[15], R(cpu__DOT__pc));
            was = R(video__DOT__dma);
        }
    }
    n = frames;
    int best = n;
    if (ok[n]) best = n + drift;
    else for (int at = n > window ? n - window : 1; at < (int)ref.size() && at <= n + window; at++)
        if (distance(last, ref[at]) < distance(last, ref[best])) best = at;
    printf("%d of %d pictures found, the last one's %d frames away (%ld pixels); pc %06x, emulator %06x; of %ld bus cycles waits: memory %ld, copying %ld, Z80 %ld, chips %ld%s; not found:", found, frames, best - n,
           distance(last, ref[best]), R(cpu__DOT__pc), md.cpu.pc, cycles, late, wait_dma, wait_win, wait_dev, R(cpu__DOT__halted) ? "; HALTED" : "");
    int parts = 0;
    for (int i = 1; i <= frames; i++)
        if (!ok[i] && (i == 1 || ok[i - 1])) {
            int e = i;
            while (e < frames && !ok[e + 1]) e++;
            if (++parts <= 12) printf(" %d-%d", i, e);
        }
    printf(parts > 12 ? " ... %d parts\n" : "\n", parts);
    f = fopen(argv[5], "wb");
    fprintf(f, "P6 640 240 255\n");
    for (int y = 0; y < 240; y++)
        for (int x = 0; x < 640; x++) {
            const picture &p = x < 320 ? last : ref[best];
            const int px = x % 320 < p.w && y < p.h ? p.px[y * MD_W + x % 320] : 0;
            fputc((px >> 11) * 255 / 31, f); fputc((px >> 5 & 63) * 255 / 63, f); fputc((px & 31) * 255 / 31, f);
        }
    fclose(f);
    return found * 10 < frames * 9;
}
