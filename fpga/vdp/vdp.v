// The Mega Drive's VDP: ports, registers, FIFO, DMA, memories, counters and
// interrupts. The picture is drawn by vdp_draw.v. Runs at 54 MHz; a line is
// LINE clocks, and begins where the V counter goes on, at the end of the
// picture part of the line before (as in md-touch4).
//
// CPU side: sel is high during a bus cycle at C00000-C0000F, ack answers it.
// DMA from the 68000's memory: m_req with m_addr until m_ack brings m_data.
// While dma_bus is high the 68000 must not have the bus.
module vdp #(
    parameter LINE = 3440
) (
    input             clk,
    input             reset,
    input             pal,

    input             sel,
    input             we,
    input       [3:1] a,
    input      [15:0] d,
    output reg [15:0] q,
    output            ack,

    output            dma_bus,
    output reg        m_req = 0,
    output     [23:1] m_addr,
    input             m_ack,
    input      [15:0] m_data,

    output reg  [2:0] ipl = 0,
    input             iack,
    output            zint,            // the Z80's interrupt: a line long

    // The picture: even lines go into one half of a buffer, odd ones into the other. Line n is
    // there from clock 3150 of its line on, until clock 1050 of the line after the next
    output            line_1,          // for a clock: line 1 begins
    output            o_we,            // the pixels as they go in, for tests
    output     [19:0] o_px,
    output      [8:0] o_line,
    output            h40,
    output            v30,
    input             px_clk,          // reading it: {brightness, B, G, R}, a clock later
    input       [9:0] px_a,            // {lowest bit of the line, x}
    output reg [10:0] px_q
);
    // ---- registers ----
    reg  [7:0]   r [0:23];
    wire [191:0] regs;
    genvar g;
    generate for (g = 0; g < 24; g = g + 1) begin : flat assign regs[8*g+:8] = r[g]; end endgenerate
    integer i, j;
    assign h40 = r[12][0];
    wire   two = r[12][2:1] == 3;

    // ---- counters ----
    reg [11:0] hc = 0;
    reg [8:0]  line = 0;
    reg        odd = 0;
    reg [21:0] vscroll = 0;
    reg [7:0]  hint = 0;
    reg        hint_due = 0, vflag = 0, virq = 0;
    reg        tall = 0;                                    // 240 lines, for the frame
    assign     v30 = tall;
    wire [8:0] height = tall ? 9'd240 : 9'd224;
    wire [8:0] lines  = pal ? 9'd313 : 9'd262;
    wire       h_end  = hc == LINE - 1;
    wire [8:0] line_n = line == lines - 1 ? 9'd0 : line + 1'b1;
    reg  [21:0] vs_now = 0;                                 // the first two of vertical scroll memory
    localparam DRAW_AT = 150 * 7, VFLAG_AT = 82 * 7, VINT_AT = 110 * 7;

    wire draw = hc == DRAW_AT && line < height;
    wire six  = virq && r[1][5];
    assign zint = line == height ? hc >= VINT_AT : line == height + 1 && hc < VINT_AT;
    always @(posedge clk) begin
        hc <= h_end ? 12'd0 : hc + 1'b1;
        if (iack) begin                                     // it clears the higher one, whichever the CPU took
            if (six) begin virq <= 0; vflag <= 0; end
            else hint_due <= 0;
        end
        if (h_end) begin
            line    <= line_n;
            vscroll <= vs_now;
            if (line_n == 0) begin
                odd  <= !odd;
                tall <= r[1][3];
            end
            if (line_n == 0 ? r[10] == 0 : line_n <= height && hint == 0) begin
                hint     <= r[10];
                hint_due <= 1;
            end else if (line_n == 0) hint <= r[10] - 1'b1;
            else hint <= line_n <= height ? hint - 1'b1 : r[10];
        end
        if (line == height && hc == VFLAG_AT) vflag <= 1;
        if (line == height && hc == VINT_AT) virq <= vflag;
        if (reset) {hc, line, hint_due, vflag, virq} <= 0;
    end

    // An interrupt that comes up is seen by the CPU a little later: one caused by a
    // register write only after the next instruction
    wire [2:0] level = six ? 3'd6 : hint_due && r[0][4] ? 3'd4 : 3'd0;
    reg  [5:0] late = 0;
    always @(posedge clk)
        if (level <= ipl) begin ipl <= level; late <= 0; end
        else if (late == 50) ipl <= level;
        else late <= late + 1'b1;

    // The H counter: 211 (171) steps in a line, with a jump
    reg [11:0] hacc = 0;
    reg [7:0]  hv = 0;
    wire [12:0] hacc_n = hacc + (h40 ? 13'd211 : 13'd171);
    always @(posedge clk)
        if (h_end || reset) begin hacc <= 0; hv <= h40 ? 8'hA6 : 8'h86; end
        else if (hacc_n >= LINE) begin
            hacc <= hacc_n - LINE;
            hv   <= h40 && hv == 8'hB6 ? 8'hE4 : !h40 && hv == 8'h93 ? 8'hE9 : hv + 1'b1;
        end else hacc <= hacc_n[11:0];
    wire [8:0] v_last = pal ? (tall ? 9'h10A : 9'h102) : 9'h0EA;
    wire [8:0] v_skip = line > v_last ? line - (lines - 9'd256) : line;
    wire [7:0] v_read = two ? {v_skip[6:0], v_skip[7]} : v_skip[7:0];

    // ---- memories. Port B of the video memory is for the CPU and DMA ----
    reg  [16:0] addr = 0;
    reg  [5:0]  code = 0;
    reg         pending = 0, fill = 0;
    wire [13:0] va;
    reg  [31:0] vd;
    reg  [15:0] vb_a;
    reg  [31:0] vb_q;
    reg  [3:0]  vb_we;
    reg  [31:0] vb_d;
    generate for (g = 0; g < 4; g = g + 1) begin : lane     // 0 is the byte at the lowest address
        wire [7:0] qa, qb;
        always @* begin
            vd[31-8*g-:8]   = qa;
            vb_q[31-8*g-:8] = qb;
        end
        vram8 m (.clk(clk), .aa(va), .qa(qa), .ab(vb_a[15:2]), .we(vb_we[g]), .d(vb_d[31-8*g-:8]), .qb(qb));
    end endgenerate

    (* ram_style = "distributed" *) reg [8:0]  cram  [0:63];
    (* ram_style = "distributed" *) reg [10:0] vsram [0:63];
    initial for (j = 0; j < 64; j = j + 1) begin cram[j] = 0; vsram[j] = 0; end
    wire [5:0]  cr_a, vs_a;
    wire [8:0]  cr_d = cram[cr_a];
    wire [10:0] vs_d = vsram[vs_a];

    // ---- when the VDP takes something: 18 (16) bytes in a line of picture, 205 (167) in a blank one ----
    wire      blank = !r[1][6] || line >= height;
    reg [7:0] sc = 0;
    wire      slot = sc == 0;
    always @(posedge clk) sc <= reset ? 8'd0 : slot ? (blank ? (h40 ? 8'd16 : 8'd20) : (h40 ? 8'd190 : 8'd214)) : sc - 1'b1;

    // ---- FIFO of four writes ----
    (* ram_style = "distributed" *) reg [35:0] fifo [0:3];
    reg  [1:0]  f_in = 0, f_out = 0;
    reg  [2:0]  f_n = 0;
    wire        f_full = f_n[2], f_empty = f_n == 0;
    wire [35:0] f_top = fifo[f_out];
    wire [15:0] f_d = f_top[15:0], f_a = f_top[31:16];
    wire [3:0]  f_code = f_top[35:32];
    reg         half = 0;                                   // video memory takes a word in two bytes

    // ---- DMA ----
    localparam [2:0] D_NONE = 0, D_BUS = 1, D_FILL = 2, D_COPY = 3, D_COPY2 = 4, D_COPY3 = 5;
    reg  [2:0]  dma = D_NONE;
    reg  [15:0] fill_d;
    wire [15:0] len = {r[20], r[19]}, from = {r[22], r[21]};
    wire        dma_last = len == 1;
    assign dma_bus = dma == D_BUS;
    assign m_addr  = {r[23][6:0], from};
    wire        push_dma = m_req && m_ack;

    // ---- the CPU's cycles ----
    reg  done = 0;
    reg  fill_wait = 0;                                     // the word that starts a fill is on its way
    assign ack = done;
    wire go     = sel && !done;
    wire at_d   = a[3:2] == 0, at_c = a[3:2] == 1;
    wire push_cpu = go && we && at_d && !f_full && dma == D_NONE && !fill_wait;
    reg  [1:0] rd = 0;                                      // steps of reading a memory
    wire rd_ok  = go && !we && at_d && f_empty && dma == D_NONE && !fill_wait;
    wire push   = push_cpu || push_dma;
    wire pop    = !f_empty && slot && (half || f_code != 1);
    reg  over = 0, hit = 0;                                 // sprites: too many, two met
    wire d_over, d_hit;
    wire v_blank = (line >= height && line < lines - 1) || !r[1][6];
    wire [15:0] status = {6'b001101, f_empty, f_full, vflag, over, hit, two && odd, v_blank, hc < 770,
                          dma == D_FILL || dma >= D_COPY, pal};

    // what goes into video memory this clock
    wire        w_fifo = pop && f_code == 1;
    wire        w_fill = dma == D_FILL && slot && f_empty;
    wire        w_copy = dma == D_COPY3;
    wire [7:0]  copy_b = vb_q[31 - 8*from[1:0] -: 8];
    reg  [7:0]  copy_r;
    always @* begin
        vb_a  = dma == D_COPY || dma == D_COPY2 ? from : dma == D_NONE || !f_empty ? (f_empty ? addr[15:0] : f_a) : addr[15:0];
        vb_we = 0;
        vb_d  = {2{f_a[0] ? {f_d[7:0], f_d[15:8]} : f_d}};
        if (w_fifo) vb_we = f_a[1] ? 4'b1100 : 4'b0011;
        if (w_fill && code[3:0] == 1) begin                 // the other byte of the word
            vb_we = 4'b0001 << (addr[1:0] ^ 2'd1);
            vb_d  = {4{fill_d[15:8]}};
        end
        if (w_copy) begin
            vb_we = 4'b0001 << addr[1:0];
            vb_d  = {4{copy_r}};
        end
    end

    // colours and scroll: from the FIFO, or a fill
    wire        w_small = pop || (w_fill && code[3:0] != 1);
    wire [3:0]  s_code  = pop ? f_code : code[3:0];
    wire [5:0]  s_a     = pop ? f_a[6:1] : addr[6:1];
    wire [15:0] s_d     = pop ? f_d : fill_d;
    always @(posedge clk) begin
        if (w_small && s_code == 3) cram[s_a] <= {s_d[11:9], s_d[7:5], s_d[3:1]};
        if (w_small && s_code == 5 && s_a < 40) begin
            vsram[s_a] <= s_d[10:0];
            if (s_a == 0) vs_now[10:0]  <= s_d[10:0];
            if (s_a == 1) vs_now[21:11] <= s_d[10:0];
        end
    end
    wire [8:0]  cr_q = cram[addr[6:1]];
    wire [10:0] vs_q = vsram[addr[6:1]];

    always @(posedge clk) begin
        if (push) begin
            fifo[f_in] <= {code[3:0], addr[15:0], push_dma ? m_data : d};
            f_in <= f_in + 1'b1;
        end
        if (pop) f_out <= f_out + 1'b1;
        f_n <= f_n + push - pop;
        if (slot && !f_empty && f_code == 1) half <= !half;

        if (!sel) done <= 0;
        if (d_over) over <= 1;
        if (d_hit)  hit  <= 1;

        // the CPU
        if (push_cpu) begin
            done    <= 1;
            pending <= 0;
            addr    <= addr + r[15];
            if (fill) begin
                fill      <= 0;
                fill_wait <= 1;
                fill_d    <= d;
            end
        end
        if (rd_ok) begin
            rd <= rd + 1'b1;
            if (rd == 2) begin
                rd      <= 0;
                done    <= 1;
                pending <= 0;
                addr    <= addr + r[15];
                q <= code[3:0] == 0 ? (addr[1] ? vb_q[15:0] : vb_q[31:16])
                   : code[3:0] == 4 ? (addr[6:1] < 40 ? {5'd0, vs_q} : 16'd0)
                   : code[3:0] == 8 ? {4'd0, cr_q[8:6], 1'b0, cr_q[5:3], 1'b0, cr_q[2:0], 1'b0} : 16'd0;
            end
        end
        if (go && !at_d && !(at_c && we)) begin             // status and counters
            done <= 1;
            q    <= at_c ? status : {v_read, hv};
            if (at_c && !we) begin
                pending <= 0;
                over    <= d_over;
                hit     <= d_hit;
            end
        end
        if (go && at_c && we && dma == D_NONE && !fill_wait) begin
            done <= 1;
            if (!pending) begin
                if (d[15:14] == 2) begin
                    if (d[12:8] < 24 && (r[1][2] || d[12:8] <= 10)) r[d[12:8]] <= d[7:0];
                    code[1:0] <= 2;
                end else begin
                    pending     <= 1;
                    addr[13:0]  <= d[13:0];
                    code[1:0]   <= d[15:14];
                end
            end else begin
                pending     <= 0;
                addr[15:14] <= d[1:0];
                code[5:2]   <= d[7:4];
                if (d[7] && r[1][4]) begin
                    code[5] <= 0;
                    if (r[23][7:6] == 2)      fill <= 1;
                    else if (r[23][7:6] == 3) dma  <= D_COPY;
                    else                      dma  <= D_BUS;
                end
            end
        end

        // DMA: the registers count
        if (fill_wait && f_empty) begin
            fill_wait <= 0;
            dma       <= D_FILL;
        end
        if (dma == D_BUS) m_req <= m_req ? !m_ack : f_n < 3;
        if (push_dma || w_fill || w_copy) begin
            addr           <= addr + r[15];
            {r[20], r[19]} <= len - 1'b1;
            if (!w_fill) {r[22], r[21]} <= from + 1'b1;
            if (dma_last) begin
                dma   <= D_NONE;
                m_req <= 0;
            end else if (w_copy) dma <= D_COPY;
        end
        if (dma == D_COPY && slot && f_empty) dma <= D_COPY2;
        if (dma == D_COPY2) begin
            copy_r <= copy_b;
            if (slot) dma <= D_COPY3;
        end

        if (reset) begin
            {pending, fill, fill_wait, dma, m_req, f_in, f_out, f_n, half, done, rd, over, hit} <= 0;
            for (i = 0; i < 24; i = i + 1) r[i] <= i == 12 ? 8'h81 : i == 15 ? 8'h02 : 8'h00;
        end
    end

    // ---- the picture ----
    wire        busy;
    wire [8:0]  o_x;
    wire [10:0] o_d;
    vdp_draw painter (
        .clk(clk), .start(draw), .line(line), .odd(odd), .regs(regs), .vscroll(vscroll), .busy(busy),
        .overflow(d_over), .collision(d_hit), .va(va), .vd(vd), .vs_a(vs_a), .vs_d(vs_d), .c_a(cr_a), .c_d(cr_d),
        .out_we(o_we), .out_x(o_x), .out_d(o_d)
    );
    (* ram_style = "block" *) reg [10:0] out [0:1023];
    always @(posedge clk) if (o_we) out[{line[0], o_x}] <= o_d;
    assign o_px   = {o_x, o_d};
    assign o_line = line;
    assign line_1 = h_end && line_n == 1;
    always @(posedge px_clk) px_q <= out[px_a];
endmodule

// 16 KB with two ports: A reads, B reads or writes. yosys uses twice the blocks
// for this, so they are placed by hand: eight of 16K x 1
module vram8 (
    input         clk,
    input  [13:0] aa, ab,
    input         we,
    input   [7:0] d,
    output  [7:0] qa, qb
);
`ifdef YOSYS
    genvar i;
    generate for (i = 0; i < 8; i = i + 1) begin : b
        wire [14:0] na, nb;
        DPB #(.READ_MODE0(1'b0), .READ_MODE1(1'b0), .WRITE_MODE0(2'b00), .WRITE_MODE1(2'b00),
              .BIT_WIDTH_0(1), .BIT_WIDTH_1(1), .BLK_SEL_0(3'b000), .BLK_SEL_1(3'b000), .RESET_MODE("SYNC")) ram (
            .DOA({na, qa[i]}), .DOB({nb, qb[i]}), .DIA(16'h0000), .DIB({15'h0000, d[i]}),
            .BLKSELA(3'b000), .BLKSELB(3'b000), .ADA(aa), .ADB(ab), .WREA(1'b0), .WREB(we),
            .CLKA(clk), .CLKB(clk), .CEA(1'b1), .CEB(1'b1), .OCEA(1'b1), .OCEB(1'b1), .RESETA(1'b0), .RESETB(1'b0));
    end endgenerate
`else
    reg [7:0] m [0:16383];
    reg [7:0] ra, rb;
    always @(posedge clk) begin
        ra <= m[aa];
        if (we) m[ab] <= d; else rb <= m[ab];
    end
    assign qa = ra;
    assign qb = rb;
`endif
endmodule
