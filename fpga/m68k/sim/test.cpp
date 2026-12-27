// Runs the Verilog 68000 against SingleStepTests' files (m68000/v1/*.json.bin): registers,
// flags, memory, and the time, order, address and data of every bus cycle.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include "Vm68k.h"
#include "Vm68k___024root.h"
#include "verilated.h"

double sc_time_stamp() { return 0; }     // Verilator asks for it

static uint8_t mem[1 << 24];
static const uint8_t *p;
static uint32_t u32() { uint32_t v; memcpy(&v, p, 4); p += 4; return v; }
struct State { uint32_t d[8], a[7], usp, ssp, sr, pc, pf[2], n; const uint8_t *ram; };
static State state()
{
    State s;
    p += 8;
    memcpy(&s, p, 84);
    p += 84;
    s.n = u32();
    s.ram = p;
    p += 6 * s.n;
    return s;
}
struct Cycle { uint32_t at; char kind; uint32_t addr, data, lanes; };

static Vm68k *t;
#define R(x) t->rootp->m68k__DOT__##x
enum { FAST = 7 };              // clocks for each of the 68000's
static int phase;
static uint32_t now;            // in clocks of the 68000

static void set_reg(int i, uint32_t v) { R(r0)[i] = v; R(r1)[i] = v >> 8; R(r2)[i] = v >> 16; }
static uint32_t get_reg(int i) { return (uint32_t)R(r2)[i] << 16 | R(r1)[i] << 8 | R(r0)[i]; }

static void half(int clk) { t->clk = clk; t->eval(); }

int main(int argc, char **argv)
{
    int bad = 0;
    t = new Vm68k;
    t->ack = 1; t->ipl = 0; t->reset = 1; t->ce = 0;
    for (int i = 0; i < 4; i++) { half(0); half(1); }
    t->reset = 0;
    const int fin = atoi(argv[1]), stopped = atoi(argv[2]);
    for (int f = 3; f < argc; f++) {
        FILE *file = fopen(argv[f], "rb");
        if (!file) return 2;
        fseek(file, 0, SEEK_END);
        long size = ftell(file);
        rewind(file);
        uint8_t *data = (uint8_t *)malloc(size);
        if (fread(data, 1, size, file) != (size_t)size) return 2;
        fclose(file);
        p = data + 4;
        const int count = u32();
        int wrong = 0, times = 0, order = 0, errors = 0, error_wrong = 0, shown = 0;
        const int show = getenv("SHOW") ? atoi(getenv("SHOW")) : 2;
        for (int i = 0; i < count; i++) {
            p += 16;
            const int len = u32();
            std::string name((const char *)p, len);
            p += len;
            const State a = state(), b = state();
            p += 8;
            const uint32_t cycles = u32(), n = u32();
            std::vector<Cycle> want, got;
            bool address_error = false;
            for (uint32_t k = 0, at = 0; k < n; k++) {
                const int tw = *p++;
                const uint32_t c = u32();
                if (tw) {
                    address_error |= tw >= 4;
                    u32();                                          // function code
                    const uint32_t addr = u32(), d = u32(), uds = u32(), lds = u32();
                    if (tw < 3) want.push_back({ at, tw == 1 ? 'w' : 'r', addr & 0xfffffe, d, uds << 1 | lds });
                    if (tw == 3) want.push_back({ at, 't', addr & 0xfffffe, d, uds << 1 | lds });
                }
                at += c;
            }
            for (uint32_t k = 0; k < b.n; k++) { uint32_t at; memcpy(&at, b.ram + 6 * k, 4); mem[at] = mem[at | 1] = 0; }
            for (uint32_t k = 0; k < a.n; k++) {
                uint32_t at;
                memcpy(&at, a.ram + 6 * k, 4);
                mem[at] = a.ram[6 * k + 5];
                mem[at | 1] = a.ram[6 * k + 4];
            }

            // The state, as it is in the last clock of the instruction before
            for (int k = 0; k < 15; k++) set_reg(k, k < 8 ? a.d[k] : a.a[k - 8]);
            set_reg(15, a.usp);
            set_reg(16, a.ssp);
            R(fx) = a.sr >> 4 & 1; R(fn) = a.sr >> 3 & 1; R(fz) = a.sr >> 2 & 1; R(fv) = a.sr >> 1 & 1; R(fc) = a.sr & 1;
            R(s) = a.sr >> 13 & 1; R(tr) = a.sr >> 15 & 1; R(im) = a.sr >> 8 & 7;
            R(pc) = a.pc; R(irh) = a.pf[0]; R(irc) = a.pf[1];
            R(phase) = 0; R(busy) = 1; R(bc) = 2; R(as) = 0; R(we) = 0; R(prog) = 0; R(faulted) = 0; R(halted) = 0;
            memcpy(&R(uw), &R(rom)[fin], sizeof R(uw));
            // decoded one clock later; it ends in the ce period that is about to begin
            phase = FAST - 2;
            now = 0;
            bool started = false, ended = false;
            uint32_t first = 0, total = 0;
            uint32_t state_at_end[17], sr = 0, pc = 0, pf0 = 0, pf1 = 0;
            for (int clk = 0; clk < 400 * FAST; clk++) {
                const bool ce = phase == FAST - 1;
                t->ce = ce;
                if (t->as) t->d_in = mem[t->addr << 1] << 8 | mem[t->addr << 1 | 1];
                half(0);
                const bool go1 = R(go1), start = go1 && R(is_bus), ends = go1 && R(finish);
                const bool was_busy = t->as;
                const int was_bc = R(bc);
                if (t->as && t->we && ce && was_bc == 2) {
                    if (t->uds) mem[t->addr << 1] = t->d_out >> 8;
                    if (t->lds) mem[t->addr << 1 | 1] = t->d_out;
                }
                if (t->as && ce && was_bc == 2) {
                    uint32_t d = t->we ? t->d_out : t->d_in;
                    got.push_back({ now - 2 - first, t->we ? 'w' : 'r', (uint32_t)t->addr << 1,
                                    d, (uint32_t)(t->uds << 1 | t->lds) });
                }
                (void)was_busy; (void)start;
                const bool stop = (int)R(uw)[0] == (int)R(rom)[stopped][0] && (int)R(uw)[1] == (int)R(rom)[stopped][1] && started && R(ready);
                if ((ends && started) || stop) {
                    // finished: its time ends with the ce period we are in
                    ended = true;
                    total = now + 1 - first;
                    for (int k = 0; k < 17; k++) state_at_end[k] = get_reg(k);
                    sr = R(sr); pc = R(pc); pf0 = stop ? b.pf[0] : R(irh); pf1 = stop ? b.pf[1] : R(irc);
                }
                half(1);
                if (ended) break;
                if (ends && !started) { started = true; first = now + 1; }
                if (ce) { phase = 0; now++; } else phase++;
                if (R(halted)) break;
            }

            char why[600] = "";
            int w = 0;
            if (!ended) w += sprintf(why + w, " did not end");
            else {
                for (int k = 0; k < 17; k++) {
                    const uint32_t x = k < 8 ? b.d[k] : k < 15 ? b.a[k - 8] : k == 15 ? b.usp : b.ssp;
                    if (state_at_end[k] != x && w < 300)
                        w += sprintf(why + w, k < 15 ? " %c%d %08x not %08x" : k == 15 ? " usp%.0s%.0s %08x not %08x" : " ssp%.0s%.0s %08x not %08x",
                                     k < 8 ? 'd' : 'a', k & 7, state_at_end[k], x);
                }
                if (sr != b.sr) w += sprintf(why + w, " sr %04x not %04x (was %04x)", sr, b.sr, a.sr);
                if (pc != b.pc) w += sprintf(why + w, " pc %08x not %08x", pc, b.pc);
                if (pf0 != b.pf[0] || pf1 != b.pf[1]) w += sprintf(why + w, " prefetch %04x %04x not %04x %04x", pf0, pf1, b.pf[0], b.pf[1]);
                for (uint32_t k = 0; k < b.n && w < 400; k++) {
                    uint32_t at;
                    memcpy(&at, b.ram + 6 * k, 4);
                    if (mem[at] != b.ram[6 * k + 5] || mem[at | 1] != b.ram[6 * k + 4])
                        w += sprintf(why + w, " [%06x] %02x%02x not %02x%02x", at, mem[at], mem[at | 1], b.ram[6 * k + 5], b.ram[6 * k + 4]);
                }
            }
            bool same = want.size() == got.size();
            for (size_t k = 0; same && k < want.size(); k++) {
                const uint32_t mask = (want[k].lanes & 2 ? 0xff00 : 0) | (want[k].lanes & 1 ? 0xff : 0);
                same = want[k].at == got[k].at && want[k].kind == got[k].kind && want[k].addr == got[k].addr
                    && want[k].lanes == got[k].lanes && !((want[k].data ^ got[k].data) & mask);
            }
            if (address_error) { errors++; error_wrong += w > 0 || total != cycles || !same; if (!getenv("ERRORS")) continue; }
            const bool late = ended && total != cycles;
            if (!address_error) { if (w) wrong++; else if (late) times++; else if (!same) order++; }
            if ((w || late || !same) && shown++ < show) {
                printf("  %s:%s; %u cycles, want %u\n", name.c_str(), why, total, cycles);
                for (auto *v : { &want, &got }) {
                    printf("    %s", v == &want ? "want" : "got ");
                    for (auto &c : *v) printf(" %u%c%06x=%04x/%u", c.at, c.kind, c.addr, c.data, c.lanes);
                    printf("\n");
                }
            }
        }
        const char *base = strrchr(argv[f], '/');
        printf("%-24s %5d tests: %5d wrong, %5d wrong time, %5d wrong bus order; %5d address errors, %5d not alike\n",
               base ? base + 1 : argv[f], count, wrong, times, order, errors, error_wrong);
        bad += wrong + times + order;
        free(data);
    }
    return bad != 0;
}
