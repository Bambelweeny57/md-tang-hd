// Both CPUs, the VDP and the sound chips, with 4 KB of program and 2 KB of work
// memory: a first piece of the machine to come.  The first 64 frames, those that are a power of
// two, and each 256th: it sends "F<frame> <checksum of all its pixels> <and of its sound>"
// over serial: the same in simulation and on the board.
module mini #(
    parameter DIV = 469
) (
    input         clk,                 // 54 MHz
    input         reset,
    output        line_1,
    output        h40, v30,
    input         px_clk,
    input   [9:0] px_a,
    output [10:0] px_q,
    output reg [15:0] frames = 0,
    output            sample,          // for a clock, 48000 times a second: new left and right from the next one on
    output signed [15:0] left, right,
    output        tx
);
    reg [2:0] div = 0;
    wire ce = div == 6;
    always @(posedge clk) div <= ce || reset ? 3'd0 : div + 1'b1;

    wire [23:1] addr, m_addr;
    wire        as, we, uds, lds, iack, v_ack, dma_bus, m_req;
    wire [15:0] dout, v_q;
    wire [2:0]  ipl;
    reg  [15:0] rom [0:2047];
    initial $readmemh("rom.hex", rom);
    reg  [7:0]  ram_h [0:1023], ram_l [0:1023];

    wire [23:1] at = dma_bus ? m_addr : addr;
    wire        is_vdp = addr[23:21] == 3'b110;
    wire        is_z   = addr[23:16] == 8'hA0;
    wire        is_ctl = addr[23:8] == 16'hA111 || addr[23:8] == 16'hA112;
    wire [7:0]  fm_q, fm_d;
    wire [15:0] z_q;
    wire        z_ack, zint, chip_reset, fm_we, psg_we, w_req;
    wire [1:0]  fm_a;
    reg  [15:0] rom_q, ram_q;
    reg         hi, m_ack = 0, m_wait = 0;
    reg  [1:0]  age = 0;                                    // clocks the CPU's cycle has had the memory
    always @(posedge clk) begin
        rom_q <= rom[at[11:1]];
        ram_q <= {ram_h[at[10:1]], ram_l[at[10:1]]};
        if (as && we && !dma_bus && addr[23:21] == 3'b111) begin
            if (uds) ram_h[addr[10:1]] <= dout[15:8];
            if (lds) ram_l[addr[10:1]] <= dout[7:0];
        end
        hi    <= at[23];
        age   <= !as || dma_bus ? 2'd0 : age[1] ? age : age + 1'b1;
        m_ack <= m_req && dma_bus && !m_ack && m_wait;
        m_wait <= m_req && !m_ack;
    end
    wire [15:0] mem_q = hi ? ram_q : rom_q;

    m68k cpu (.clk(clk), .reset(reset), .ce(ce), .addr(addr), .as(as), .we(we), .uds(uds), .lds(lds), .d_out(dout),
              .d_in(is_vdp ? v_q : is_z || is_ctl ? z_q : mem_q), .ack(is_vdp ? v_ack : is_z || is_ctl ? z_ack : age[1]), .ipl(ipl), .iack(iack), .rst_out(), .tas());

    wire        o_we;
    wire [19:0] o_px;
    vdp video (.clk(clk), .reset(reset), .pal(1'b0), .sel(as && is_vdp), .we(we), .a(addr[3:1]), .d(dout), .q(v_q), .ack(v_ack),
               .dma_bus(dma_bus), .m_req(m_req), .m_addr(m_addr), .m_ack(m_ack), .m_data(mem_q), .ipl(ipl), .iack(iack), .zint(zint),
               .line_1(line_1), .o_we(o_we), .o_px(o_px), .o_line(), .h40(h40), .v30(v30), .px_clk(px_clk), .px_a(px_a), .px_q(px_q));

    zbus sound (.clk(clk), .reset(reset), .rst(1'b0), .sel(as && is_z), .ctl(as && is_ctl), .we(we), .uds(uds), .lds(lds), .a(addr[15:1]), .d(dout),
                .q(z_q), .ack(z_ack), .int_(zint), .chip_reset(chip_reset), .fm_we(fm_we), .fm_a(fm_a), .fm_d(fm_d), .fm_q(fm_q),
                .psg_we(psg_we), .w_req(w_req), .w_we(), .w_a(), .w_d(), .w_q(8'hff), .w_ack(w_req));     // nothing in the window here
    wire signed [16:0] fm_l, fm_r;
    wire [13:0] psg_out;
    fm    music (.clk(clk), .reset(chip_reset), .we(fm_we), .a(fm_a), .d(fm_d), .status(fm_q), .sample(), .left(fm_l), .right(fm_r));
    psg   beeps (.clk(clk), .reset(reset), .we(psg_we), .d(fm_d), .out(psg_out));
    mix48 mixer (.clk(clk), .reset(reset), .fm_l(fm_l), .fm_r(fm_r), .psg(psg_out), .tick(sample), .left(left), .right(right));

    // ---- the checksums, sent as line 1 begins ----
    reg  [31:0] sum = 0, sum_r;
    reg  [31:0] snd = 0, snd_r;                             // of all sound so far
    reg  [15:0] frame_r;
    reg  [4:0]  pos = 25;
    wire        busy;
    wire [3:0]  digit = pos < 5 ? frame_r >> (4 * (4 - pos)) : pos < 14 ? sum_r >> (4 * (13 - pos)) : snd_r >> (4 * (22 - pos));
    wire [7:0]  ch = pos == 0 ? "F" : pos == 5 || pos == 14 ? " " : pos == 23 ? 8'h0D : pos == 24 ? 8'h0A
                   : digit < 10 ? 8'h30 + digit : 8'h37 + digit;
    reg  [7:0]  ch_r;
    reg         go = 0;
    always @(posedge clk) begin
        if (o_we) sum <= {sum[30:0], sum[31]} ^ {12'h000, o_px};
        ch_r <= ch;
        if (sample) snd <= {snd[30:0], snd[31]} ^ {left, right};
        go   <= pos != 25 && !busy && !go;
        if (go && !busy) pos <= pos + 1'b1;
        if (line_1) begin
            frames <= frames + 1'b1;
            sum    <= 0;
            if (frames < 64 || (frames & (frames - 1'b1)) == 0 || frames[7:0] == 0) begin
                sum_r   <= sum;
                snd_r   <= snd;
                frame_r <= frames;
                pos     <= 0;
            end
        end
        if (reset) begin
            frames <= 0;
            sum    <= 0;
            snd    <= 0;
            pos    <= 25;
        end
    end
    uart_tx #(.DIV(DIV)) uart (.clk(clk), .data(ch_r), .send(go && !busy), .busy(busy), .tx(tx));
endmodule
