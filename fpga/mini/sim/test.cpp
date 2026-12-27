// Runs mini.v: prints what it sends over serial, and saves the picture of one frame
//   test frames file.ppm reset     reset: for so many clocks; it must make no difference
// The program expects no exception but the interrupt (vector at 78): any other is a fault
#include <cstdio>
#include <cstdlib>
#include "Vmini.h"
#include "Vmini___024root.h"
#include "verilated.h"
double sc_time_stamp() { return 0; }
int main(int argc, char **argv)
{
    const int frames = atoi(argv[1]);
    static unsigned char pic[240][320][3];
    static const int level[15] = { 0, 29, 52, 70, 87, 101, 116, 130, 144, 158, 172, 187, 206, 228, 255 };
    Vmini *t = new Vmini;
    t->reset = 1;
    bool was = false, bad = false;
    int vectors = 0;
    for (long n = 0; t->frames <= frames && !bad; n++) {
        t->clk = 0; t->eval();
        auto &r = *t->rootp;
        if (r.mini__DOT__go && !r.mini__DOT__busy) putchar(r.mini__DOT__ch_r);
        if (r.mini__DOT__o_we) {
            const int v = r.mini__DOT__o_px, x = v >> 11, y = r.mini__DOT__video__DOT__line, l = v >> 9 & 3;
            for (int k = 0; k < 3; k++) { const int c = v >> (3 * k) & 7; pic[y][x][k] = level[l == 0 ? c : l == 1 ? 2 * c : c + 7]; }
        }
        const bool as = !t->reset && r.mini__DOT__as;
        const unsigned at = r.mini__DOT__addr << 1;
        if (as && !was && !r.mini__DOT__we && at < 0x78) {
            // after reset 0, 2, 4, 6, whole words
            bad = vectors >= 4 || at != 2u * vectors || !r.mini__DOT__uds || !r.mini__DOT__lds;
            if (bad) printf("WRONG: read of %06x in frame %d, clock %ld\n", at, t->frames, n);
            vectors++;
        }
        was = as;
        t->clk = 1; t->eval();
        if (n == atoi(argv[3])) t->reset = 0;
        if (n > (frames + 3L) * 262 * 3440) break;
    }
    FILE *f = fopen(argv[2], "wb");
    fprintf(f, "P6 320 224 255\n");
    fwrite(pic, 1, 320 * 224 * 3, f);
    fclose(f);
    return bad;
}
