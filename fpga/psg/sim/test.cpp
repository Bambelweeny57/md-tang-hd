// The Verilog PSG against md-touch4's psg.c (changed by test_psg.py so that it goes on when silent): random writes
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include "Vpsg.h"
#include "Vpsg___024root.h"
#include "verilated.h"
double sc_time_stamp() { return 0; }
extern "C" {
#include "chips.h"
}
static uint32_t rs;
static uint32_t rnd(uint32_t n) { rs ^= rs << 13; rs ^= rs >> 17; rs ^= rs << 5; return (rs >> 3) % n; }
int main(int argc, char **argv)
{
    rs = atoi(argv[1]) * 2654435761u | 1;
    Vpsg *t = new Vpsg;
    auto clk = [&]() { t->clk = 0; t->eval(); t->clk = 1; t->eval(); };
    t->reset = 1; for (int i = 0; i < 8; i++) clk();
    t->reset = 0;
    psg_reset();
    uint32_t part = 0;
    int32_t dc = 0;
    long bad = 0, loud = 0, n = 0;
    auto write = [&](uint8_t v) { psg_write(v); t->rootp->psg__DOT__div = 100; t->we = 1; t->d = v; clk(); t->we = 0; };
    write(0xe0 | rnd(8));
    for (; n < 200000 && !bad; n++) {
        if (n < 40 || !rnd(20)) for (int k = rnd(4); k; k--) {
            const uint32_t w = rnd(8);
            write(w < 2 ? 0x90 | rnd(4) << 5 | rnd(16) : w == 2 ? 0xe0 | rnd(8) : w < 6 ? 0x80 | rnd(3) << 5 | rnd(16) : rnd(3) ? rnd(8) : rnd(64));
        }
        part += 144 * 7;
        const int ticks = part / 240;
        part %= 240;
        int32_t sum = 0;
        for (int k = 0; k < ticks; k++) {
            t->rootp->psg__DOT__div = 100;
            for (int i = 0; i < 10; i++) clk();             // the sum is ready
            sum += t->out;
            t->rootp->psg__DOT__div = 239;
            for (int i = 0; i < 6; i++) clk();              // a tick
        }
        sum = sum * 16 / ticks;
        dc += (sum - dc) >> 10;
        if (sum == 0 && dc < 1024 && dc > -1024) dc = 0;
        const int32_t mine = (sum - dc) >> 4;
        int32_t c[2] = { 0, 0 };
        psg_run(c, 1);
        if (sum) loud++;
        if (mine != c[0]) { bad++; printf("  sample %ld: %d not %d\n", n, mine, c[0]); }
    }
    printf("%s: %ld samples, %ld not silent\n", bad ? "WRONG" : "same", n, loud);
    return bad != 0;
}
