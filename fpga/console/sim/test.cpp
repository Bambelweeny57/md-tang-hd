// The console with an SD card made of a file:  test card frames kind [frame:buttons:length | shot=frame ...]
// kind: 0 an old card that counts in bytes, 1 a new one, 2 none; 3 as 1, but every 50th block comes wrong
// Buttons: SACBRLDU, times 256 for pad 2; from the PC, or with PINS=1 from pads on the connectors. MENU=frame:ms presses
// the menu switch (by the clock: no frames pass while it is held). Prints what comes over serial; writes shot_<frame>.ppm, and at the end memory.bin
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <vector>
#include "Vconsole.h"
#include "Vconsole___024root.h"
#include "verilated.h"
double sc_time_stamp() { return 0; }
static Vconsole *t;
#define R(x) t->rootp->console__DOT__##x
static uint16_t mem[0x400000], pic[240][320];

static struct {
    FILE *f;
    int kind, bits = 0, in = 0, out = 0xff, got = 0, wake = 3, clocks = 0, reads = 0, early = 0;
    uint8_t cmd[6];
    bool idle = true, app = false, clk = false;
    std::deque<uint8_t> send;
    static uint16_t crc(const uint8_t *p, int n)
    {
        uint16_t c = 0;
        while (n--) { c ^= *p++ << 8; for (int i = 0; i < 8; i++) c = c & 0x8000 ? c << 1 ^ 0x1021 : c << 1; }
        return c;
    }
    void command()
    {
        const int n = cmd[0] & 63;
        const uint32_t arg = cmd[1] << 24 | cmd[2] << 16 | cmd[3] << 8 | cmd[4];
        send = { 0xff };
        const bool was = app;
        app = false;
        if (n == 0) { idle = true; if (cmd[5] != 0x95) printf("WRONG sum of CMD0\n"); send.push_back(1); }
        else if (n == 8) { if (!kind) send.push_back(5); else for (int v : { 1, 0, 0, 1, 0xaa }) send.push_back(v); }
        else if (n == 55) { app = true; send.push_back(idle); }
        else if (n == 41 && was) { if (!--wake) idle = false; send.push_back(idle); }
        else if (n == 58) for (int v : { 0, 0xc0, 0xff, 0x80, 0 }) send.push_back(v);
        else if (n == 16) send.push_back(0);
        else if (n == 17 && !idle) {
            const uint64_t at = kind ? (uint64_t)arg * 512 : arg;
            uint8_t b[514] = {};
            fseek(f, at, SEEK_SET);
            if (fread(b, 1, 512, f) != 512 || at % 512) { printf("WRONG read at %llx\n", (unsigned long long)at); send.push_back(0x40); return; }
            const uint16_t c = crc(b, 512);
            b[512] = c >> 8; b[513] = c;
            if (kind == 3 && ++reads % 50 == 7) b[reads % 512] ^= 4;
            send.push_back(0);
            for (int i = 0; i < 20; i++) send.push_back(0xff);
            send.push_back(0xfe);
            send.insert(send.end(), b, b + 514);
        } else { printf("WRONG command %d\n", n); send.push_back(4); }
    }
    int tick(bool c, bool cs, bool mosi)            // gives MISO
    {
        if (kind == 2) return 1;
        if (c && !clk) {
            if (cs) { early++; }
            else {
                in = (in << 1 | mosi) & 0xff;
                if (++bits == 8) {
                    bits = 0;
                    if (got || (in & 0xc0) == 0x40) { cmd[got++] = in; if (got == 6) { got = 0; if (early < 74) printf("WRONG: too few clocks before\n"); command(); } }
                }
            }
        }
        if (!c && clk && !cs) {
            if (!bits) { out = 0xff; if (!send.empty()) { out = send.front(); send.pop_front(); } }
            else out = out << 1 | 1;
        }
        clk = c;
        return cs ? 1 : out >> 7 & 1;
    }
} card;

int main(int argc, char **argv)
{
    card.f = fopen(argv[1], "rb");
    const int frames = atoi(argv[2]);
    card.kind = atoi(argv[3]);
    if (!card.f) return 2;
    for (auto &x : mem) x = 0xdead;
    t = new Vconsole;
    t->reset = 1; t->rx = 1; t->sd_miso = 1; t->pin1 = t->pin2 = 63;
    const bool pins = getenv("PINS");
    int menu_at = -1, menu_ms = 0, held = 0;
    long pressed = 0;
    if (getenv("MENU")) sscanf(getenv("MENU"), "%d:%d", &menu_at, &menu_ms);
    std::deque<int> select(10, 3);
    int n = 0, line = 0, wait = 0, refresh = 0, blackout = 0;
    static const uint8_t level[15] = { 0, 29, 52, 70, 87, 101, 116, 130, 144, 158, 172, 187, 206, 228, 255 };
    static uint32_t past[24];
    const uint32_t oops = getenv("OOPS") ? strtoul(getenv("OOPS"), nullptr, 16) : ~0u;
    std::deque<int> miso(2, 1);
    for (long clk = 0; n < frames; clk++) {
        if (clk == 100) t->reset = 0;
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
        miso.push_back(card.tick(t->sd_clk, t->sd_cs, t->sd_mosi));     // the card takes its time: 37 ns
        miso.pop_front();
        t->sd_miso = miso.front();
        select.push_back(t->pad_th);                                     // a pad's chip and cable: 185 ns
        const int th = select.front();
        select.pop_front();
        if (pins) {
            auto pad = [](int b, bool high) { return ~(high ? b & 63 : (b >> 6 & 3) << 4 | 12 | (b & 3)) & 63; };
            t->pin1 = pad(held & 255, th & 1);
            t->pin2 = pad(held >> 8, th & 2);
        }
        // the switch: a wire that shakes for a moment every frame, and the real press
        const bool press = menu_at >= 0 && n >= menu_at && pressed < menu_ms * 54000L;
        pressed += press;
        t->to_menu = press || (menu_at >= 0 && line == 50);
        t->clk = 0; t->eval();
        if (R(tx_send)) { putchar(R(tx_d)); fflush(stdout); }
        if (t->o_we && (t->o_px >> 11) < 320 && t->o_line < 240) pic[t->o_line][t->o_px >> 11] = t->o_px & 2047;
        if (t->o_line != line) {
            line = t->o_line;
            if (!line) {
                n++;
                int v = 0;
                for (int i = 4; i < argc; i++) {
                    int at, b, len;
                    if (sscanf(argv[i], "%d:%i:%d", &at, &b, &len) == 3 && n >= at && n < at + len) v |= b;
                    if (sscanf(argv[i], "shot=%d", &at) == 1 && at == n) {
                        char name[40];
                        sprintf(name, "shot_%05d.ppm", n);
                        FILE *f = fopen(name, "wb");
                        fprintf(f, "P6 320 224 255\n");
                        for (int y = 0; y < 224; y++)
                            for (int x = 0; x < 320; x++)
                                for (int k = 0; k < 3; k++) { const int c = pic[y][x], l = c >> 9, s = c >> 3 * k & 7; fputc(level[l == 0 ? s : l == 1 ? 2 * s : s + 7], f); }
                        fclose(f);
                    }
                }
                R(pc__DOT__pads) = pins ? 0 : (v & 255) << 8 | v >> 8;
                held = v;
                if (getenv("PC")) printf("[%d: pc %06x bus %06x]\n", n, R(md__DOT__cpu__DOT__pc), R(md__DOT__c_addr) << 1);
            }
        }
        t->clk = 1; t->eval();
        if (R(md__DOT__cpu__DOT__pc) != past[0]) { memmove(past + 1, past, sizeof past - sizeof *past); past[0] = R(md__DOT__cpu__DOT__pc); }
        if (t->menu && past[0] >= oops && past[0] <= oops + 6) {           // the menu's own fault: where it came from, and stop
            printf("WRONG: a fault after");
            for (int i = 23; i >= 0; i--) printf(" %x", past[i]);
            printf("\n");
            break;
        }
        if (R(start) && getenv("STOP")) { printf("started in frame %d\n", n); break; }
    }
    printf("cart %02x%08x%08x menu %d\n", (unsigned)(R(cart)[2] >> 16 & 255), 0u, 0u, t->menu);
    printf("CART %06x%08x%08x\n", (unsigned)(R(cart)[2] & 0xffffff), R(cart)[1], R(cart)[0]);
    FILE *f = fopen("memory.bin", "wb");
    for (auto x : mem) { fputc(x >> 8, f); fputc(x & 255, f); }
    fclose(f);
    return 0;
}
