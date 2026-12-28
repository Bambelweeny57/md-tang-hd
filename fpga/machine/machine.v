// The Mega Drive: both CPUs, the VDP and the sound chips on the console's buses.
// Work RAM, game and battery memory are outside, behind one port of 16 bits (the SDRAM):
//   000000 the game, 7E0000 work RAM, 7F0000 battery memory. What the game does not fill has to hold FF.
//
// The 68000's bus has three masters: the 68000, the VDP while it copies (dma_bus), and the
// Z80 through its window (win). The window takes the bus between two cycles of the 68000.
module machine #(
    parameter LINE = 3440              // clocks in a line of the picture
) (
    input         clk,                 // 54 MHz
    input         reset,
    input         pal,
    input         abroad,              // not a Japanese console
    // The menu runs instead of a game: its program and hardware (fpga/console/boot.v) are at 000000 and A15000, and
    // 400000 and 600000 show the first 4 MB of the memory, 800000 the last 2: RAM and battery memory are there too
    input         menu,
    output        x_go, x_we, x_regs,
    output [12:1] x_a,
    output [15:0] x_d,
    input  [15:0] x_q,
    // the cartridge
    input         big,                 // more than 4 MB: banks of 512 KB
    input         sram,                // battery memory, from and to these words
    input         sram_first,          // it is there from the start, not only when switched on
    input  [23:1] sram_from, sram_to,
    input         ee,                  // or serial memory: how it is wired, as eeprom.v has it
    input  [31:0] ee_wires,            // {a_bytes, size, page, scl_at, in_at, out_at}
    // memory: mem_req stays until mem_ack; mem_q is taken with it
    output reg        mem_req = 0,
    output reg        mem_we = 0,
    output reg [22:1] mem_a,
    output reg [15:0] mem_d,
    output reg  [1:0] mem_be,
    input      [15:0] mem_q,
    input             mem_ack,
    // pads: TH and the six others, low when pressed; pad_th drives TH
    input   [6:0] pad1, pad2,
    output  [1:0] pad_th,
    // picture, as in vdp.v
    output        line_1,
    output        h40, v30,
    input         px_clk,
    input   [9:0] px_a,
    output [10:0] px_q,
    output            o_we,
    output     [19:0] o_px,
    output      [8:0] o_line,
    // sound
    output               sample,       // for a clock, 48000 times a second: new left and right from the next one on
    output signed [15:0] left, right
);
    reg [2:0] div = 0;
    wire ce = div == 6;
    always @(posedge clk) div <= ce || reset ? 3'd0 : div + 1'b1;

    // ---- who has the bus ----
    wire [23:1] c_addr, m_addr;
    wire        c_as, c_we, c_uds, c_lds, c_tas, c_rst, iack;
    wire [15:0] c_d;
    wire        dma_bus, m_req;
    wire        w_req, w_we;
    wire [23:0] w_a;
    wire  [7:0] w_d;
    reg         win = 0;
    // The write that starts a copy has to end, though the VDP has the bus by then: or it is done again after
    wire        c_go = c_as && (!dma_bus || c_addr[23:21] == 3'b110);
    wire        as   = win ? w_req : c_go;
    wire [23:1] addr = win ? w_a[23:1] : c_addr;
    wire        we   = win ? w_we : c_we;
    wire        uds  = win ? !w_a[0] : c_uds;
    wire        lds  = win ? w_a[0] : c_lds;
    wire [15:0] d    = win ? {w_d, w_d} : c_d;
    always @(posedge clk) win <= !reset && w_req && (win || (!c_as && !dma_bus));

    // ---- where to ----
    reg  sram_on = 0;
    wire is_ee   = ee && sram_on && addr == 23'h100000;
    wire is_show = menu && (addr[23:22] == 1 || addr[23:21] == 4);   // 400000 to 9FFFFF
    wire is_cart = (addr[23:22] == 0 && !is_ee && !menu) || is_show;
    wire is_ram  = addr[23:21] == 3'b111;
    wire is_vdp  = addr[23:21] == 3'b110 && !addr[4];
    wire is_psg  = addr[23:21] == 3'b110 && addr[4:3] == 2;
    wire is_z    = addr[23:16] == 8'hA0 && !win;
    wire is_a1   = addr[23:16] == 8'hA1;
    wire is_ctl  = is_a1 && (addr[15:8] == 8'h11 || addr[15:8] == 8'h12) && !win;
    wire is_io   = is_a1 && addr[15:5] == 0;
    wire is_x    = menu && (addr[23:22] == 0 || (is_a1 && addr[15:8] == 8'h50));
    wire is_bank = is_a1 && addr[15:8] == 8'h30;

    // ---- memory, for the bus or the VDP's copying ----
    wire        by_dma = dma_bus && !win;
    wire [23:1] at     = by_dma ? m_addr : addr;
    reg  [3:0]  bank [0:7];                                 // of 512 KB
    integer     i;
    wire        at_cart = at[23:22] == 0, at_ram = at[23:21] == 3'b111;
    wire        in_sram = sram && sram_on && at >= sram_from && at <= sram_to;
    reg         mem_done = 0, m_ack = 0, for_dma = 0, for_ee = 0;
    wire        e_req, e_we;
    wire [12:0] e_a;
    wire  [7:0] e_d;
    wire        e_ack = mem_req && mem_ack && for_ee;
    reg  [15:0] mem_r;
    always @(posedge clk) begin
        m_ack <= 0;
        if (!as) mem_done <= 0;
        if (mem_req) begin
            if (mem_ack) begin
                mem_req <= 0;
                mem_r   <= mem_q;
                if (for_dma) m_ack <= 1; else if (!for_ee) mem_done <= 1;
                for_ee <= 0;
            end
        end else if (by_dma ? m_req && !m_ack : as && !mem_done && (is_cart || is_ram)) begin
            for_dma <= by_dma;
            mem_a   <= at_ram ? {7'b1111110, at[15:1]} : menu ? {at[23], at[23] | at[21], at[20:1]}
                     : in_sram ? {7'b1111111, at[15:1]} : {bank[at[21:19]], at[18:1]};
            mem_we  <= !by_dma && we;
            mem_be  <= {uds, lds};
            mem_d   <= d;
            // the ROM cannot be written, and the RAM does not take TAS's write
            if (!by_dma && we && ((at_cart && !in_sram && !menu) || (c_tas && !win))) mem_done <= 1;
            else if (by_dma && !at_cart && !at_ram) begin mem_r <= 16'hffff; m_ack <= 1; end
            else mem_req <= 1;
        end else if (e_req) begin                           // in a pause of the others
            {mem_req, for_ee, for_dma} <= 3'b110;
            mem_a  <= {10'b1111111000, e_a[12:1]};
            mem_we <= e_we;
            mem_be <= {!e_a[0], e_a[0]};
            mem_d  <= {e_d, e_d};
        end
        if (reset) {mem_req, mem_done, m_ack, for_ee} <= 0;
    end

    // ---- pads and the console's own registers ----
    reg  [7:0] io_data [0:2];
    reg  [6:0] io_ctrl [0:2];
    reg  [7:0] io_ser  [0:2];
    wire [3:0] io_n = addr[4:1];
    reg  [7:0] io_q;
    function [7:0] port(input [7:0] data, input [6:0] ctrl, input [6:0] in);
        port = {data[7], (data[6:0] & ctrl) | (in & ~ctrl)};
    endfunction
    assign pad_th = {!io_ctrl[1][6] || io_data[1][6], !io_ctrl[0][6] || io_data[0][6]};
    always @(posedge clk) begin
        case (io_n)
            0:       io_q <= {abroad, pal, 6'b100000};
            1:       io_q <= port(io_data[0], io_ctrl[0], pad1);
            2:       io_q <= port(io_data[1], io_ctrl[1], pad2);
            3:       io_q <= port(io_data[2], io_ctrl[2], 7'h7f);
            4:       io_q <= {io_ser[0][0], io_ctrl[0]};
            5:       io_q <= {io_ser[1][0], io_ctrl[1]};
            6:       io_q <= {io_ser[2][0], io_ctrl[2]};
            7, 10, 13: io_q <= 8'hff;
            default: io_q <= 8'h00;
        endcase
        if (as && we && is_io && lds) begin
            if (io_n >= 1 && io_n <= 3) io_data[io_n - 1] <= d[7:0];
            if (io_n >= 4 && io_n <= 6) begin io_ctrl[io_n - 4] <= d[6:0]; io_ser[io_n - 4][0] <= d[7]; end
        end
        if (as && we && is_bank && lds) begin
            if (addr[3:1] == 0) sram_on <= (sram || ee) && d[0];
            else if (big) bank[addr[3:1]] <= d[3:0];
        end
        if (reset) begin
            for (i = 0; i < 3; i = i + 1) begin io_data[i] <= 0; io_ctrl[i] <= 0; io_ser[i] <= 0; end
            for (i = 0; i < 8; i = i + 1) bank[i] <= i;
            sram_on <= (sram && sram_first) || ee;
        end
    end

    reg  [1:0]  age = 0;                                    // clocks of a cycle with what answers at once
    wire [15:0] ee_q;
    eeprom serial (.clk(clk), .reset(reset), .a_bytes(ee_wires[31:30]), .size(ee_wires[29:17]), .page(ee_wires[16:12]), .scl_at(ee_wires[11:8]),
                   .in_at(ee_wires[7:4]), .out_at(ee_wires[3:0]), .we(as && we && is_ee && age == 0), .uds(uds), .lds(lds), .d(d), .q(ee_q),
                   .m_req(e_req), .m_we(e_we), .m_a(e_a), .m_d(e_d), .m_q(e_a[0] ? mem_q[7:0] : mem_q[15:8]), .m_ack(e_ack));

    assign x_go = as && is_x && age == 0, x_we = we, x_regs = addr[23], x_a = addr[12:1], x_d = d;

    // ---- the answer ----
    wire        v_ack, z_ack;
    wire [15:0] v_q, z_q;
    reg  [15:0] last = 0;                                   // what was on the bus: stays on lines nobody drives
    wire        ack = is_cart || is_ram ? mem_done : is_vdp ? v_ack : is_z || is_ctl ? z_ack : age[1];
    wire [15:0] q   = is_cart || is_ram ? mem_r : is_vdp ? v_q : is_z ? z_q : is_ctl ? {last[15:9], z_q[8], last[7:0]}
                    : is_x ? x_q : is_ee ? ee_q : is_io ? {io_q, io_q} : is_a1 ? 16'h0000 : 16'hffff;
    always @(posedge clk) begin
        age <= !as ? 2'd0 : age[1] ? age : age + 1'b1;
        if (c_as && !win && ack) last <= c_we ? c_d : q;
        if (reset) begin age <= 0; last <= 0; end
    end

    // ---- the chips ----
    wire  [2:0] ipl;
    wire        zint, chip_reset, fm_we, zp_we;
    wire  [1:0] fm_a;
    wire  [7:0] fm_d, fm_q;
    m68k cpu (.clk(clk), .reset(reset), .ce(ce), .addr(c_addr), .as(c_as), .we(c_we), .uds(c_uds), .lds(c_lds), .d_out(c_d),
              .d_in(q), .ack(!win && c_go && ack), .ipl(ipl), .iack(iack), .rst_out(c_rst), .tas(c_tas));

    vdp #(.LINE(LINE)) video (.clk(clk), .reset(reset), .pal(pal), .sel(as && is_vdp), .we(we), .a(addr[3:1]), .d(d), .q(v_q), .ack(v_ack),
               .dma_bus(dma_bus), .m_req(m_req), .m_addr(m_addr), .m_ack(m_ack), .m_data(mem_r), .ipl(ipl), .iack(iack), .zint(zint),
               .line_1(line_1), .o_we(o_we), .o_px(o_px), .o_line(o_line), .h40(h40), .v30(v30), .px_clk(px_clk), .px_a(px_a), .px_q(px_q));

    zbus sound (.clk(clk), .reset(reset), .rst(c_rst), .sel(as && is_z), .ctl(as && is_ctl), .we(we), .uds(uds), .lds(lds), .a(addr[15:1]),
                .d(d), .q(z_q), .ack(z_ack), .int_(zint), .chip_reset(chip_reset), .fm_we(fm_we), .fm_a(fm_a), .fm_d(fm_d), .fm_q(fm_q),
                .psg_we(zp_we), .w_req(w_req), .w_we(w_we), .w_a(w_a), .w_d(w_d), .w_q(w_a[0] ? q[7:0] : q[15:8]), .w_ack(win && ack));

    // The PSG has two ways in. The sound side's own cannot wait
    reg         p_new = 0;
    reg  [7:0]  p_d;
    always @(posedge clk) begin
        if (as && we && is_psg && lds && age == 0) begin p_new <= 1; p_d <= d[7:0]; end
        else if (!zp_we) p_new <= 0;
        if (reset) p_new <= 0;
    end
    wire signed [16:0] fm_l, fm_r;
    wire [13:0] psg_out;
    fm    music (.clk(clk), .reset(chip_reset), .we(fm_we), .a(fm_a), .d(fm_d), .status(fm_q), .sample(), .left(fm_l), .right(fm_r));
    psg   beeps (.clk(clk), .reset(reset), .we(zp_we || p_new), .d(zp_we ? fm_d : p_d), .out(psg_out));
    mix48 mixer (.clk(clk), .reset(reset), .fm_l(fm_l), .fm_r(fm_r), .psg(psg_out), .tick(sample), .left(left), .right(right));
endmodule
