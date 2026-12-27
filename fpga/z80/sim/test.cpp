// The Verilog Z80 against md-touch4's (z80_core.h), an instruction at a time.
//   test random seed count     random registers and memory, and an interrupt now and then
//   test sst file              SingleStepTests, as made smaller by test_z80.py
// Compared: registers, flags, T-states, and every bus cycle in its order.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include "Vz80.h"
#include "Vz80___024root.h"
#include "verilated.h"
double sc_time_stamp() { return 0; }

struct cyc { uint8_t kind, v; uint16_t a; };               // R W I O
static cyc mine[64], theirs[64];
static int n_mine, n_theirs;
static uint8_t mem[65536], cmem[65536], io_value;
static void note(char k, uint16_t a, uint8_t v) { if (n_theirs < 64) theirs[n_theirs++] = { (uint8_t)k, v, a }; }
#define Z80_READ(z, a) cmem[(uint16_t)(a)]
#define Z80_TRACE_READ(z, a, v) note('R', a, v)
#define Z80_WRITE(z, a, v) do { note('W', a, v); cmem[(uint16_t)(a)] = v; } while (0)
#define Z80_CONTEND(z, a) ((void)0)
#define Z80_IDLE(z, a, n) ((z)->t += (n))
#define Z80_IN(z, a) (note('I', a, io_value), (z)->t += 4, io_value)
#define Z80_OUT(z, a, v) (note('O', a, v), (z)->t += 4)
#include "z80_core.h"

static Vz80 *t;
#define V(x) t->rootp->z80__DOT__##x
static uint32_t rs = 1;
static uint32_t rnd(uint32_t n) { rs ^= rs << 13; rs ^= rs >> 17; rs ^= rs << 5; return (rs >> 3) % n; }
static int ticks, div_, wait_;
static bool before;
static bool clk()                       // is it the last of an instruction?
{
    div_ = div_ == 14 ? 0 : div_ + 1;
    t->ce = div_ == 0;
    if (t->ce) ticks++;
    t->ack = 0;
    if (t->rd || t->wr) {
        if (!before) {
            before = true;
            wait_ = rnd(4);
            if (n_mine < 64) mine[n_mine++] = { (uint8_t)(t->io ? (t->rd ? 'I' : 'O') : t->rd ? 'R' : 'W'), (uint8_t)(t->wr ? t->dout : t->io ? io_value : mem[t->addr]), t->addr };
        }
        if (!wait_--) {
            t->ack = 1;
            t->din = t->io ? io_value : mem[t->addr];
            if (t->wr && !t->io) mem[t->addr] = t->dout;
            before = false;
        }
    }
    t->clk = 0; t->eval();
    const bool fin = V(fin);
    t->clk = 1; t->eval();
    return fin;
}
// To the end of an instruction, that is, just before the next one asks for the bus. Gives its T-states
static int step(bool irq = false)
{
    n_mine = 0;
    V(tc) = 0; V(phase) = 0;
    div_ = 13; ticks = 0;
    int n = 0;
    for (;; n++) {
        if (clk() && n > 2) break;
        if (n > 5000) return -1;
    }
    const int now = ticks + V(tc) - irq;                    // an instruction begins with a tick, an interrupt before one
    while (t->rd || t->wr) { V(phase) = 0; clk(); }       // a write that still waits for its answer
    return now;
}
static uint8_t &reg(int n) { return V(regs)[n]; }
static uint16_t pair(int n) { return reg(n) << 8 | reg(n + 1); }
static void set(int n, uint16_t v) { reg(n) = v >> 8; reg(n + 1) = v; }
static void put(const z80_t &z)
{
    V(ba) = rnd(2); V(bx) = rnd(2);
    const int b = V(bx) * 8, o = 8 - b;
    set(b, z.bc.w); set(b + 2, z.de.w); set(b + 4, z.hl.w); set(o, z.bc2.w); set(o + 2, z.de2.w); set(o + 4, z.hl2.w);
    reg(V(ba) * 8 + 7) = z.af.b.h; V(f) = z.af.b.l; reg(!V(ba) * 8 + 7) = z.af2.b.h; reg(14) = z.af2.b.l;
    set(16, z.ix.w); set(18, z.iy.w); set(20, z.sp.w); set(22, z.pc.w); set(24, z.wz.w);
    reg(28) = z.i; reg(29) = z80_get_r(&z);
    V(iff1) = z.iff1; V(iff2) = z.iff2; V(im) = z.im; V(q) = z.q != 0; V(halt) = z.halted; V(ei) = 0; V(phase) = 0;
}
static void get(z80_t &z)
{
    const int b = V(bx) * 8, o = 8 - b;
    z.bc.w = pair(b); z.de.w = pair(b + 2); z.hl.w = pair(b + 4); z.bc2.w = pair(o); z.de2.w = pair(o + 2); z.hl2.w = pair(o + 4);
    z.af.w = reg(V(ba) * 8 + 7) << 8 | V(f); z.af2.w = reg(!V(ba) * 8 + 7) << 8 | reg(14);
    z.ix.w = pair(16); z.iy.w = pair(18); z.sp.w = pair(20); z.pc.w = pair(22); z.wz.w = pair(24);
    z.i = reg(28); z80_set_r(&z, reg(29));
    z.iff1 = V(iff1); z.iff2 = V(iff2); z.im = V(im); z.halted = V(halt);
}
static int shown;
static bool same(const z80_t &a, const z80_t &b, const char *name, int ta, int tb)
{
    char why[400] = "";
    int w = 0;
#define CHK(n, x) if (a.x != b.x) w += sprintf(why + w, " " n " %x not %x", a.x, b.x)
    CHK("AF", af.w); CHK("BC", bc.w); CHK("DE", de.w); CHK("HL", hl.w); CHK("IX", ix.w); CHK("IY", iy.w); CHK("SP", sp.w); CHK("PC", pc.w);
    CHK("WZ", wz.w); CHK("AF'", af2.w); CHK("BC'", bc2.w); CHK("DE'", de2.w); CHK("HL'", hl2.w); CHK("I", i); CHK("im", im);
    CHK("iff1", iff1); CHK("iff2", iff2); CHK("halt", halted);
    if (z80_get_r(&a) != z80_get_r(&b)) w += sprintf(why + w, " R %x not %x", z80_get_r(&a), z80_get_r(&b));
    if (ta != tb) w += sprintf(why + w, " T %d not %d", ta, tb);
    bool bus = n_mine == n_theirs;
    for (int i = 0; bus && i < n_mine; i++) bus = mine[i].kind == theirs[i].kind && mine[i].a == theirs[i].a && mine[i].v == theirs[i].v;
    if (!bus) {
        w += sprintf(why + w, " bus");
        for (int i = 0; i < n_mine && i < 8; i++) w += sprintf(why + w, " %c%04x=%02x", mine[i].kind, mine[i].a, mine[i].v);
        w += sprintf(why + w, " not");
        for (int i = 0; i < n_theirs && i < 8; i++) w += sprintf(why + w, " %c%04x=%02x", theirs[i].kind, theirs[i].a, theirs[i].v);
    }
    if (w && shown++ < 12) printf("  %s:%s\n", name, why);
    return !w;
}
static void begin()
{
    t = new Vz80;
    z80_init_tables();
    t->reset = 1; t->int_ = 0;
    for (int i = 0; i < 40; i++) clk();
    t->reset = 0;
    step();                                                 // the reset routine
}

static int random_test(uint32_t seed, long count)
{
    rs = seed * 2654435761u | 1;
    long bad = 0, taken = 0;
    static uint8_t seen[3][256];
    z80_t z, m;
    memset(&m, 0, sizeof m);
    begin();
    { z80_t r; memset(&r, 0, sizeof r); get(m); z80_reset(&r); m.t = 0; n_mine = n_theirs = 0; if (!same(m, r, "reset", 0, 0)) bad++; }
    for (long n = 0; n < count && bad < 40; n++) {
        if (n % 64 == 0) {
            for (int i = 0; i < 65536; i++) mem[i] = rnd(256);
            memcpy(cmem, mem, 65536);
        }
        memset(&z, 0, sizeof z);
        for (uint16_t *p : { &z.af.w, &z.bc.w, &z.de.w, &z.hl.w, &z.ix.w, &z.iy.w, &z.sp.w, &z.pc.w, &z.wz.w, &z.af2.w, &z.bc2.w, &z.de2.w, &z.hl2.w }) *p = rnd(65536);
        if (!rnd(4)) z.bc.b.h = rnd(3);
        if (!rnd(4)) z.bc.w = rnd(3);
        if (!rnd(8)) z.af.b.h = cmem[z.hl.w];
        z.i = rnd(256); z80_set_r(&z, rnd(256));
        z.iff1 = rnd(2); z.iff2 = rnd(2); z.im = rnd(3); z.q = rnd(2) ? z.af.b.l : 0; z.halted = !rnd(50);
        z.ei_t = z.ldair_t = Z80_NEVER;
        io_value = rnd(256);
        const int kind = rnd(8), pre = rnd(256), op = rnd(256);
        uint16_t at = z.pc.w;
        auto poke = [&](uint8_t v) { mem[at] = cmem[at] = v; at++; };
        if (kind < 2) poke(0xed);
        else if (kind == 2) poke(0xcb);
        else if (kind < 5) poke(pre & 1 ? 0xdd : 0xfd);
        else if (kind == 5) { poke(pre & 1 ? 0xdd : 0xfd); poke(0xcb); poke(rnd(256)); }
        else if (kind == 6 && !rnd(4)) { poke(0xdd); poke(0xfd); }
        poke(kind < 2 && rnd(2) ? 0xa0 | (op & 0x1b) : kind < 2 ? 0x40 | (op & 0x3f) : op);
        char name[64];
        sprintf(name, "%02x %02x %02x %02x", mem[z.pc.w], mem[(uint16_t)(z.pc.w + 1)], mem[(uint16_t)(z.pc.w + 2)], mem[(uint16_t)(z.pc.w + 3)]);
        put(z);
        // an interrupt that is there as the instruction ends
        t->int_ = !rnd(6);
        const bool irq = t->int_;
        n_theirs = 0;
        z.t = 0;
        do { const uint16_t pc = z.pc.w; z80_step(&z); if (!(z.ei_t == z.t && z.pc.w == (uint16_t)(pc + 1) && (cmem[pc] == 0xdd || cmem[pc] == 0xfd))) break; } while (1);
        int tm = step();
        get(m);
        if (irq && z.iff1 && z.ldair_t == z.t) z.af.b.l &= ~4;         // the chip's fault with LD A,I: here it is done already
        if (!same(m, z, name, tm, z.t)) { bad++; memcpy(mem, cmem, 65536); t->int_ = 0; if (tm < 0) return 1; if (V(upc)) step(); memcpy(mem, cmem, 65536); }
        else if (irq && z80_interrupt((n_theirs = 0, z.t = z.ei_t == z.t ? (z.ei_t = 0) : (z.ldair_t = z.ldair_t == z.t ? 0 : -1, 0), &z))) {
            taken++;
            t->int_ = 0;
            m.t = 0;
            tm = step(true);
            get(m);
            if (!same(m, z, "interrupt after that", tm, z.t)) { bad++; printf("    after %s\n", name); memcpy(mem, cmem, 65536); }
        } else if (V(upc) != 0) { bad++; printf("  %s: an interrupt that should not be\n", name); t->int_ = 0; step(); }
        t->int_ = 0;
        if (memcmp(mem, cmem, 65536)) { bad++; printf("  %s: memory differs\n", name); memcpy(mem, cmem, 65536); }
    }
    printf("%s: %ld instructions, %ld interrupts, %ld wrong\n", bad ? "WRONG" : "same", count, taken, bad);
    return bad != 0;
}

// A record: before, after: 13 pairs (AF BC DE HL IX IY SP PC WZ AF' BC' DE' HL'), I R im iff1 iff2 q; T, n RAM before, n after, n cycles; then those
static int sst(const char *path)
{
    FILE *f = fopen(path, "rb");
    if (!f) return 2;
    begin();
    long n = 0, bad = 0;
    struct __attribute__((packed)) { struct __attribute__((packed)) { uint16_t p[13]; uint8_t o[6]; } s[2]; uint16_t op; uint8_t t, before, after, bus; } r;
    struct __attribute__((packed)) { uint16_t a; uint8_t v, k; } x[64];
    while (fread(&r, sizeof r, 1, f) == 1) {
        z80_t z[2], m;
        memset(z, 0, sizeof z);
        for (int i = 0; i < 2; i++) {
            uint16_t *to[13] = { &z[i].af.w, &z[i].bc.w, &z[i].de.w, &z[i].hl.w, &z[i].ix.w, &z[i].iy.w, &z[i].sp.w, &z[i].pc.w, &z[i].wz.w, &z[i].af2.w, &z[i].bc2.w, &z[i].de2.w, &z[i].hl2.w };
            for (int k = 0; k < 13; k++) *to[k] = r.s[i].p[k];
            z[i].i = r.s[i].o[0]; z80_set_r(&z[i], r.s[i].o[1]); z[i].im = r.s[i].o[2]; z[i].iff1 = r.s[i].o[3]; z[i].iff2 = r.s[i].o[4]; z[i].q = r.s[i].o[5];
        }
        if (fread(x, 4, r.before, f) != r.before) break;
        for (int i = 0; i < r.before; i++) mem[x[i].a] = x[i].v;
        put(z[0]);
        struct { uint16_t a; uint8_t v, k; } y[64];
        if (fread(y, 4, r.after, f) != r.after || fread(x, 4, r.bus, f) != r.bus) break;
        n_theirs = 0;
        for (int i = 0; i < r.bus; i++) { note(x[i].k, x[i].a, x[i].v); if (x[i].k == 'I') io_value = x[i].v; }
        const int tm = step();
        get(m);
        z[1].halted = m.halted;                             // the files do not say
        char name[40];
        sprintf(name, "%s test %ld", strrchr(path, '/') ? strrchr(path, '/') + 1 : path, n);
        if (!same(m, z[1], name, tm, r.t)) bad++;
        V(halt) = 0;
        for (int i = 0; i < r.after; i++) if (mem[y[i].a] != y[i].v) { bad++; if (shown++ < 12) printf("  %s: [%04x] %02x not %02x\n", name, y[i].a, mem[y[i].a], y[i].v); }
        n++;
    }
    fclose(f);
    printf("%s: %ld tests, %ld wrong\n", bad || !n ? "WRONG" : "same", n, bad);
    return bad || !n;
}

int main(int argc, char **argv)
{
    if (argc < 3) return 2;
    return !strcmp(argv[1], "random") ? random_test(atoi(argv[2]), argc > 3 ? atol(argv[3]) : 100000) : sst(argv[2]);
}
