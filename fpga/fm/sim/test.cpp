// Plays the same register writes on md-touch4's YM2612 (fm.c, changed by test_fm.py so that operators that
// are not heard go on as here) and on the Verilog one, and compares each sample.
//   test rom frames           a game's writes
//   test random seed samples
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include "Vfm.h"
#include "Vfm___024root.h"
#include "verilated.h"
double sc_time_stamp() { return 0; }
extern "C" {
#include "md.h"
#include "chips.h"
void c_fm_init(void);
void c_fm_reset(void);
void c_fm_write(int part, int reg, uint8_t v);
void c_fm_run(int32_t *out, int n);
void c_fm_count(uint32_t n);            // added by test_fm.py: sets the envelope counter
}
static Vfm *t;
static long samples, wrong, loud;
static int first_l, first_r, written;
static bool keyed;                      // a key came since the last sample: other writes have to wait for one
static struct { int part, reg, v; } log_[16];

static void tick() { t->clk = 0; t->eval(); t->clk = 1; t->eval(); }
static void hold() { t->rootp->fm__DOT__t = 39; t->rootp->fm__DOT__c = 6; t->rootp->fm__DOT__i = 3; }
static void sample(int32_t *out)
{
    int32_t c[2] = { 0, 0 };
    c_fm_run(c, 1);
    do tick(); while (!t->sample);
    tick();                                             // from the first clock of a sample to the last
    for (int n = 0; n < 1007; n++) tick();
    // left and right change with the next clock: look at the sums
    const int32_t l = (int32_t)(t->rootp->fm__DOT__sum_l << 15) >> 15, r = (int32_t)(t->rootp->fm__DOT__sum_r << 15) >> 15;
    samples++;
    if (c[0] || c[1]) loud++;
    if ((l != c[0] || r != c[1]) && !wrong++) {
        printf("  sample %ld: %d %d, not %d %d; last writes", samples, l, r, c[0], c[1]);
        for (int i = written < 16 ? 0 : written - 16; i < written; i++) printf(" %d:%02x=%02x", log_[i & 15].part, log_[i & 15].reg, log_[i & 15].v);
        printf("\n");
    }
    if (out) { out[0] += c[0]; out[1] += c[1]; }
    keyed = false;
    hold();
    tick();
}
static void port(int a, int d) { hold(); t->we = 1; t->a = a; t->d = d; tick(); t->we = 0; hold(); }
static void reset()
{
    t->reset = 1;
    for (int i = 0; i < 40; i++) tick();
    t->reset = 0;
    hold();
    c_fm_reset();
    keyed = false;
}
extern "C" void fm_init(void) { c_fm_init(); }
extern "C" void fm_reset(void) { reset(); }
extern "C" void fm_write(int part, int reg, uint8_t v)
{
    if (keyed) sample(nullptr);
    log_[written++ & 15] = { part, reg, v };
    c_fm_write(part, reg, v);
    port(2 * part, reg);
    port(2 * part + 1, v);
    keyed = !part && reg == 0x28;
}
extern "C" void fm_run(int32_t *out, int n) { while (n--) { sample(out); out += 2; } }

static uint32_t rs;
static uint32_t rnd(uint32_t n) { rs ^= rs << 13; rs ^= rs >> 17; rs ^= rs << 5; return (rs >> 3) % n; }
static int timers()                     // set to go off after so many samples: does it?
{
    int bad = 0;
    for (int k = 0; k < 6; k++) {
        const int a = 1024 - 1 - rnd(60), b = 255 - rnd(4), want_a = 1024 - a, want_b = (256 - b) * 16;
        fm_write(0, 0x27, 0x30); fm_write(0, 0x24, a >> 2); fm_write(0, 0x25, a & 3); fm_write(0, 0x26, b); fm_write(0, 0x27, 0x0f);
        int got_a = 0, got_b = 0;
        for (int n = 1; n < 70; n++) {
            sample(nullptr);
            if (t->status & 1 && !got_a) got_a = n;
            if (t->status & 2 && !got_b) got_b = n;
        }
        if (got_a != want_a || got_b != want_b) { bad++; printf("  timers after %d and %d samples, not %d and %d\n", got_a, got_b, want_a, want_b); }
    }
    return bad;
}
static int random_test(uint32_t seed, int total)
{
    rs = seed * 2654435761u | 1;
    fm_init();
    fm_reset();
    for (int part = 0; part < 2; part++) for (int r = 0x30; r < 0xb8; r++) fm_write(part, r, rnd(256));
    while (samples < total) {
        if (!rnd(8)) {                  // to just before one of the slowest steps, which come every 6144 samples
            const uint32_t n = ((1 + rnd(8)) << 11) - 1 - rnd(3);
            c_fm_count(n);
            t->rootp->fm__DOT__eg_n = n;
        }
        if (!rnd(40)) {                 // a channel as loud as can be, all operators in step
            const int c = rnd(6), part = c / 3;
            for (int i = 0; i < 4; i++) {
                const int r = c % 3 + 4 * i;
                fm_write(part, 0x30 + r, 1); fm_write(part, 0x40 + r, rnd(3)); fm_write(part, 0x50 + r, 0x1f);
                fm_write(part, 0x60 + r, 0); fm_write(part, 0x70 + r, 0); fm_write(part, 0x90 + r, 0);
            }
            fm_write(part, 0xb0 + c % 3, 7);
            fm_write(0, 0x28, c % 3 + 4 * part);
            fm_write(0, 0x28, 0xf0 + c % 3 + 4 * part);
            for (int n = 200; n; n--) sample(nullptr);
        }
        const int part = rnd(2), what = rnd(20);
        if (what < 6) fm_write(0, 0x28, rnd(8) | (rnd(3) ? 0xf0 : rnd(16) << 4));
        else if (what == 6) fm_write(0, 0x22, rnd(16));
        else if (what == 7) fm_write(0, 0x27, rnd(4) << 6);
        else if (what == 8) { if (!rnd(4)) fm_write(0, 0x2b, rnd(256)); fm_write(0, 0x2a, rnd(256)); }
        else if (what < 11) { const int r = 0xa0 + rnd(3) + (rnd(4) ? 0 : 8); fm_write(part, r + 4, rnd(256)); fm_write(part, r, rnd(256)); }
        else if (what == 11) fm_write(part, 0xb0 + rnd(8), rnd(256));
        else {
            const int r = 0x30 + rnd(0x70);
            int v = rnd(256);
            if (r >> 4 == 4) v = rnd(3) ? rnd(40) : v;              // most of them loud
            if (r >> 4 == 9 && rnd(2)) v = 0;
            if (r >> 4 == 5 && rnd(2)) v |= 0x18;
            fm_write(part, r, v);
        }
        for (int n = rnd(4) ? rnd(8) : rnd(300); n; n--) sample(nullptr);
        if (wrong) break;
    }
    return timers();
}

int main(int argc, char **argv)
{
    if (argc < 3) return 2;
    t = new Vfm;
    int bad = 0;
    if (!strcmp(argv[1], "random")) bad = random_test(atoi(argv[2]), argc > 3 ? atoi(argv[3]) : 3000);
    else {
        const int frames = atoi(argv[2]);
        FILE *f = fopen(argv[1], "rb");
        if (!f) return 2;
        uint8_t *rom = (uint8_t *)calloc(1, 8 << 20);
        const size_t size = md_prepare_rom(rom, fread(rom, 1, 8 << 20, f));
        fclose(f);
        if (!size) { printf("not a game\n"); return 0; }
        static uint16_t ram[0x8000], vram[0x8000], frame[MD_W * MD_H];
        static uint8_t zram[0x2000], sram[0x10000];
        const md_memory_t m = { ram, vram, zram, sram };
        md_init(&m);
        md_insert((uint16_t *)rom, size, 0);
        md_sound_rate_set(59.9221, 48000);
        for (int n = 1; n <= frames && !wrong; n++) {
            md.pad[0] = n % 100 > 90 ? PAD_START : 0;
            md_frame(frame);
        }
    }
    printf("%s: %ld samples, %ld of them not silent, %ld differ\n", wrong || bad ? "WRONG" : "same", samples, loud, wrong);
    return wrong || bad;
}
