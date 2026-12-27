// The 68000 and the VDP with 4 KB of program and 2 KB of work memory: the first
// picture of the machine to come. Every frame that is a power of two, and then
// each 256th, it sends "F<frame> <checksum of all its pixels>" over serial: the
// same in simulation and on the board.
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
              .d_in(is_vdp ? v_q : mem_q), .ack(is_vdp ? v_ack : age[1]), .ipl(ipl), .iack(iack), .rst_out());

    wire        o_we;
    wire [19:0] o_px;
    vdp video (.clk(clk), .reset(reset), .pal(1'b0), .sel(as && is_vdp), .we(we), .a(addr[3:1]), .d(dout), .q(v_q), .ack(v_ack),
               .dma_bus(dma_bus), .m_req(m_req), .m_addr(m_addr), .m_ack(m_ack), .m_data(mem_q), .ipl(ipl), .iack(iack),
               .line_1(line_1), .o_we(o_we), .o_px(o_px), .h40(h40), .v30(v30), .px_clk(px_clk), .px_a(px_a), .px_q(px_q));

    // ---- the checksum, sent as line 1 begins ----
    reg  [31:0] sum = 0, sum_r;
    reg  [15:0] frame_r;
    reg  [4:0]  pos = 16;
    wire        busy;
    wire [3:0]  digit = pos < 5 ? frame_r >> (4 * (4 - pos)) : sum_r >> (4 * (13 - pos));
    wire [7:0]  ch = pos == 0 ? "F" : pos == 5 ? " " : pos == 14 ? 8'h0D : pos == 15 ? 8'h0A
                   : digit < 10 ? 8'h30 + digit : 8'h37 + digit;
    reg  [7:0]  ch_r;
    reg         go = 0;
    always @(posedge clk) begin
        if (o_we) sum <= {sum[30:0], sum[31]} ^ {12'h000, o_px};
        ch_r <= ch;
        go   <= pos != 16 && !busy && !go;
        if (go && !busy) pos <= pos + 1'b1;
        if (line_1) begin
            frames <= frames + 1'b1;
            sum    <= 0;
            if ((frames & (frames - 1'b1)) == 0 || frames[7:0] == 0) begin
                sum_r   <= sum;
                frame_r <= frames;
                pos     <= 0;
            end
        end
        if (reset) begin
            frames <= 0;
            sum    <= 0;
            pos    <= 16;
        end
    end
    uart_tx #(.DIV(DIV)) uart (.clk(clk), .data(ch_r), .send(go && !busy), .busy(busy), .tx(tx));
endmodule
