// Runs a game in md-touch4's emulator, and repeats all it does to the VDP on the Verilog one:
//   test rom frames every
//   test random seed rounds      nonsense in the memories and registers, but of a kind that reaches the rare cases
// Compares the memories and registers after each frame, and in every so many frames all pixels.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include "Vvdp.h"
#include "Vvdp___024root.h"
#include "verilated.h"
double sc_time_stamp() { return 0; }
extern "C" {
#include "md.h"
void c_vdp_write_data(uint32_t v);
void c_vdp_write_control(uint32_t v);
uint32_t c_vdp_read_data(void);
uint32_t c_vdp_read_status(void);
void c_vdp_draw_line(int line, uint16_t *out);
}

static Vvdp *t;
#define R(x) t->rootp->vdp__DOT__##x
static bool drawing, stuck;
static long wrong_reads, clocks_max, compared, wrong_px, wrong_lines, wrong_mem, wrong_status;
static int shown_errors, frame_no;

static uint32_t peek16(uint32_t a)
{
    const uint16_t *p = md.rmap[a >> 16];
    return p ? p[(a & 0xffff) >> 1] : a < 0xa00000 || a >= 0xe00000 ? md_read16(a) : 0xffff;
}
static void tick()
{
    R(sc) = 0;                          // never wait for a slot
    t->m_ack = 0;
    t->clk = 0; t->px_clk = 0; t->eval();
    if (t->m_req) { t->m_ack = 1; t->m_data = peek16((uint32_t)t->m_addr << 1); t->eval(); }
    t->clk = 1; t->px_clk = 1; t->eval();
}
static void idle()                      // the counters stand still in the blank part, away from all events
{
    R(hc) = 3000;
    R(line) = 250;
}
static uint32_t cycle(int a, bool we, uint32_t d)
{
    idle();
    t->sel = 1; t->we = we; t->a = a >> 1; t->d = d;
    int n = 0;
    do { tick(); idle(); } while (!t->ack && ++n < 1000000);
    const uint32_t q = t->q;
    t->sel = 0;
    do { tick(); idle(); } while ((R(f_n) || R(dma) || R(fill_wait)) && ++n < 1000000);
    if (n >= 1000000 && !stuck) { stuck = true; printf("  frame %d: stuck, dma %d\n", frame_no, R(dma)); }
    return q;
}
extern "C" void vdp_write_data(uint32_t v) { cycle(0, true, v); c_vdp_write_data(v); }
extern "C" void vdp_write_control(uint32_t v) { cycle(4, true, v); c_vdp_write_control(v); }
extern "C" uint32_t vdp_read_data(void)
{
    const uint32_t mine = cycle(0, false, 0), c = c_vdp_read_data();
    if (mine != c && wrong_reads++ < 3) printf("  frame %d: read %04x not %04x, code %x address %x\n", frame_no, mine, c, vdp.code, vdp.addr);
    return c;
}
// Its value depends on the time, which stands still here; but it ends a half written command
extern "C" uint32_t vdp_read_status(void) { cycle(4, false, 0); return c_vdp_read_status(); }

static const uint8_t level[15] = { 0, 29, 52, 70, 87, 101, 116, 130, 144, 158, 172, 187, 206, 228, 255 };
static int step(int light, int v) { return level[light == 0 ? v : light == 1 ? 2 * v : v + 7]; }
extern "C" void vdp_draw_line(int line, uint16_t *out)
{
    c_vdp_draw_line(line, out);
    if (!drawing) return;
    R(hc) = 150 * 7;
    R(line) = line;
    R(odd) = vdp.odd;
    R(vscroll) = (uint32_t)vdp.vscroll[1] << 11 | vdp.vscroll[0];
    R(tall) = md.height == 240;
    long n = 0;
    do { tick(); n++; R(hc) = 3000; } while ((R(busy) || !n || n < 5) && n < 20000);
    tick();
    if (n > clocks_max) clocks_max = n;
    int bad = 0, first = 0;
    for (int x = 0; x < md.width; x++) {
        const uint32_t c = R(out)[(line & 1) << 9 | x];
        const int l = c >> 9, r = step(l, c & 7), g = step(l, c >> 3 & 7), b = step(l, c >> 6 & 7);
        const uint16_t px = (r >> 3) << 11 | (g >> 2) << 5 | b >> 3;
        if (px != out[x] && !bad++) first = x;
    }
    compared += md.width;
    if (bad) {
        wrong_px += bad;
        if (wrong_lines++ < 4) {
            const uint32_t c = R(out)[(line & 1) << 9 | first];
            printf("  frame %d line %d: %d pixels differ from x = %d (%03x light %d, C %04x); regs", frame_no, line, bad, first, c & 511, c >> 9, out[first]);
            for (int i = 0; i < 19; i++) printf(" %02x", vdp.reg[i]);
            printf("\n");
        }
    }
}

static uint16_t ram[0x8000], vram[0x8000], frame[MD_W * MD_H];
static uint8_t zram[0x2000], sram[0x10000];

static void compare_memories()
{
    int bad = 0, at = 0;
    for (int i = 0; i < 0x4000; i++) {
        const uint32_t mine = R(lane__BRA__0__KET____DOT__m__DOT__m)[i] << 24 | R(lane__BRA__1__KET____DOT__m__DOT__m)[i] << 16
                            | R(lane__BRA__2__KET____DOT__m__DOT__m)[i] << 8 | R(lane__BRA__3__KET____DOT__m__DOT__m)[i];
        if (mine != ((uint32_t)vram[2 * i] << 16 | vram[2 * i + 1]) && !bad++) at = 4 * i;
    }
    int cr = 0, vs = 0, rg = 0;
    for (int i = 0; i < 64; i++) {
        const uint32_t c = vdp.cram[i];
        cr += R(cram)[i] != (c >> 9 & 7) << 6 | 0 ? (R(cram)[i] != ((c >> 9 & 7) << 6 | (c >> 5 & 7) << 3 | (c >> 1 & 7))) : (R(cram)[i] != ((c >> 9 & 7) << 6 | (c >> 5 & 7) << 3 | (c >> 1 & 7)));
        if (i < 40) vs += R(vsram)[i] != vdp.vsram[i];
        if (i < 24) rg += R(r)[i] != vdp.reg[i];
    }
    if ((bad || cr || vs || rg) && wrong_mem++ < 3)
        printf("  after frame %d: %d words of VRAM differ (first at %04x), %d colours, %d scrolls, %d registers\n", frame_no, bad, at, cr, vs, rg);
}

static uint32_t rs;
static uint32_t rnd(uint32_t n) { rs ^= rs << 13; rs ^= rs >> 17; rs ^= rs << 5; return (rs >> 3) % n; }
static void reg(int i, uint32_t v) { vdp.pending = false; R(pending) = 0; vdp_write_control(0x8000 | i << 8 | (v & 255)); }
static void command(uint32_t code, uint32_t a) { vdp_write_control((code & 3) << 14 | (a & 0x3fff)); vdp_write_control((code & 0x3c) << 2 | (a >> 14 & 3)); }

static int random_test(uint32_t seed, int rounds)
{
    rs = seed * 2654435761u | 1;
    static uint16_t out[MD_W];
    const md_memory_t m = { ram, vram, zram, sram };
    md_init(&m);
    uint16_t *rom = (uint16_t *)calloc(1, 1 << 20);
    for (int i = 0; i < 1 << 19; i++) rom[i] = rnd(65536);
    md_insert(rom, 1 << 20, REGION_USA);
    drawing = true;
    for (frame_no = 1; frame_no <= rounds; frame_no++) {
        reg(1, 0x54 | (rnd(20) ? 0 : 8));
        reg(12, (rnd(3) ? 0x81 : 0) | (rnd(3) ? 0 : 8) | (rnd(4) ? 0 : 6));
        reg(15, rnd(4) ? 2 : rnd(256));
        // memory: whole of it from the ROM by DMA, then smaller things
        reg(19, 0); reg(20, 0); reg(21, rnd(256)); reg(22, rnd(256)); reg(23, rnd(8));
        const int step = vdp.reg[15];
        reg(15, 2);
        command(0x21, 0);
        reg(15, step);
        for (int k = 0; k < 12; k++) {
            const int kind = rnd(4);
            reg(19, rnd(256)); reg(20, rnd(3)); reg(21, rnd(256)); reg(22, rnd(256));
            reg(23, kind == 0 ? 0x80 : kind == 1 ? 0xc0 : rnd(8));
            static const uint8_t to[4] = { 1, 1, 3, 5 };
            const int target = to[rnd(4)];
            command(0x20 | (kind == 1 ? 0 : target), rnd(65536));
            if (kind == 0) vdp_write_data(rnd(65536));
            if (vdp.fill) vdp_write_data(0);
            for (int n = rnd(6); n; n--) { command(rnd(3) ? target : 1, rnd(65536)); vdp_write_data(rnd(65536)); }
            for (int n = rnd(4); n; n--) { command(rnd(3) * 4, rnd(65536)); vdp_read_data(); }
            if (!wrong_mem) {
                compare_memories();
                if (wrong_mem) printf("    that was operation %d, %s to %d, step %d\n", k, kind == 0 ? "fill" : kind == 1 ? "copy" : "DMA", kind == 1 ? 0 : target, step);
            }
        }
        // all colours and scrolls; many empty tiles, so that the layers below are seen
        reg(15, 2);
        command(3, 0); for (int i = 0; i < 64; i++) vdp_write_data(rnd(65536));
        command(5, 0); for (int i = 0; i < 40; i++) vdp_write_data(rnd(65536));
        const int empty = rnd(100);
        for (int i = 0; i < 2048; i++) if ((int)rnd(100) < empty) { command(1, i * 32); for (int k = 0; k < 16; k++) vdp_write_data(rnd(4) ? 0 : 0xf0ee); }
        reg(0, 4 | (rnd(4) ? 0 : 0x20)); reg(2, rnd(256)); reg(3, rnd(256)); reg(4, rnd(256)); reg(5, rnd(256)); reg(7, rnd(256));
        reg(11, rnd(8)); reg(13, rnd(256)); reg(16, rnd(256)); reg(17, rnd(2) ? 0 : rnd(256)); reg(18, rnd(2) ? 0 : rnd(256));
        // sprites that crowd around one line, in a chain, some at x = 0
        const bool h40 = vdp.reg[12] & 1, two = (vdp.reg[12] & 6) == 6;
        const uint32_t table = (vdp.reg[5] & (h40 ? 0x7e : 0x7f)) << 9;
        const int max = h40 ? 80 : 64, at = rnd(200), spread = 1 + rnd(120), zero = rnd(3) ? 1000 : 30, wide = rnd(3);
        command(1, table);
        for (int i = 0; i < max; i++) {
            const int y = (at + rnd(spread) + 116) * (two ? 2 : 1);
            vdp_write_data(y & 1023);
            vdp_write_data((wide ? rnd(16) : rnd(4)) << 8 | (rnd(300) ? (i + 1) % max : rnd(128)));
            vdp_write_data(rnd(65536));
            vdp_write_data(rnd(zero) ? rnd(h40 ? 460 : 400) : 0);
        }
        if (!rnd(12)) reg(1, vdp.reg[1] & ~0x40);
        compare_memories();
        md.height = vdp.reg[1] & 8 ? 240 : 224;
        md.width = h40 ? 320 : 256;
        vdp.odd = rnd(2);
        for (int k = 0; k < 24; k++) {
            const int line = k < 20 ? (at + rnd(40)) % md.height : rnd(md.height);
            vdp.vscroll[0] = vdp.vsram[0];
            vdp.vscroll[1] = vdp.vsram[1];
            vdp.status = 0; R(over) = 0; R(hit) = 0;
            vdp_draw_line(line, out);
            if (((vdp.status & 0x40) != 0) != R(over)) { wrong_status++; if (shown_errors++ < 3) printf("  round %d line %d: sprite overflow %d, C says %d\n", frame_no, line, R(over), vdp.status >> 6 & 1); }
        }
        if (stuck) break;
    }
    const bool bad = wrong_reads || wrong_px || wrong_mem || stuck || wrong_status;
    printf("%s: %ld pixels compared, %ld differ in %ld lines; memories differ after %ld rounds, %ld wrong reads, %ld wrong overflows; a line takes %ld clocks at most\n",
           bad ? "WRONG" : "same", compared, wrong_px, wrong_lines, wrong_mem, wrong_reads, wrong_status, clocks_max);
    return bad;
}

static void start()
{
    t = new Vvdp;
    t->reset = 1; t->sel = 0; t->iack = 0; t->pal = 0;
    for (int i = 0; i < 4; i++) tick();
    t->reset = 0;
}

int main(int argc, char **argv)
{
    if (argc < 4) return 2;
    if (!strcmp(argv[1], "random")) { start(); return random_test(atoi(argv[2]), atoi(argv[3])); }
    const int frames = atoi(argv[2]), every = atoi(argv[3]);
    FILE *f = fopen(argv[1], "rb");
    if (!f) return 2;
    uint8_t *rom = (uint8_t *)calloc(1, 8 << 20);
    const size_t size = md_prepare_rom(rom, fread(rom, 1, 8 << 20, f));
    fclose(f);
    if (!size) { printf("not a game\n"); return 0; }
    start();
    const md_memory_t m = { ram, vram, zram, sram };
    md_init(&m);
    md_insert((uint16_t *)rom, size, 0);
    md_sound_rate_set(59.9221, 48000);
    for (frame_no = 1; frame_no <= frames; frame_no++) {
        // START now and then, so that more than the title is seen
        md.pad[0] = frame_no % 200 > 190 ? PAD_START : frame_no > 500 && frame_no % 40 < 20 ? PAD_RIGHT | PAD_B : 0;
        drawing = frame_no % every == 0;
        md_frame(frame);
        compare_memories();
        if (stuck) break;
    }
    const bool bad = wrong_reads || wrong_px || wrong_mem || stuck;
    printf("%s: %ld pixels compared, %ld differ in %ld lines; memories differ after %ld frames, %ld wrong reads; a line takes %ld clocks at most\n",
           bad ? "WRONG" : "same", compared, wrong_px, wrong_lines, wrong_mem, wrong_reads, clocks_max);
    return bad;
}
