// The Mega Drive on the Tang Nano 20K: machine.v, its memory in the SDRAM, picture and sound over HDMI.
// Games come from the SD card, or from the PC over serial; so do buttons, besides the pads: tools/play.py. Wires: README.md
module top (
    input        clk,                  // 27 MHz crystal
    output [5:0] led,
    input        s2,                   // back to the menu
    input        menu_n,               // the same, a switch to ground
    input  [5:0] pad1, pad2,           // low when pressed: {pin 9, 6, 4, 3, 2, 1} of the connector
    output [1:0] pad_th,               // pin 7
    input        uart_rx,
    output       uart_tx,
    output       sd_clk, sd_cs, sd_mosi, sd_1, sd_2,
    input        sd_miso,
    output       tmds_clk_p, tmds_clk_n,
    output [2:0] tmds_d_p, tmds_d_n,
    output        O_sdram_clk, O_sdram_cke, O_sdram_cs_n,
    output        O_sdram_ras_n, O_sdram_cas_n, O_sdram_wen_n,
    output [10:0] O_sdram_addr,
    output [1:0]  O_sdram_ba,
    output [3:0]  O_sdram_dqm,
    inout  [31:0] IO_sdram_dq
);
`ifndef PHASE
`define PHASE "1011"                   // of the SDRAM's clock, in 1/16: the middle of what fpga/sdram found
`define DUTY "0011"
`endif
    wire sys, lock, pix, hlock;
    rPLL #(.FCLKIN("27"), .DEVICE("GW2AR-18C"), .IDIV_SEL(0), .FBDIV_SEL(1), .ODIV_SEL(16), .PSDA_SEL(`PHASE), .DUTYDA_SEL(`DUTY)) pll (
        .CLKIN(clk), .CLKOUT(sys), .LOCK(lock), .CLKOUTP(O_sdram_clk), .CLKOUTD(), .CLKOUTD3(), .RESET(1'b0), .RESET_P(1'b0),
        .CLKFB(1'b0), .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0));
    reg [7:0] rcnt = 0;
    wire      reset = !rcnt[7];
    always @(posedge sys or negedge lock) if (!lock) rcnt <= 0; else if (reset) rcnt <= rcnt + 1'b1;

    // ---- memory ----
    wire        m_req, we, ready, valid;
    wire [22:1] a;
    wire [15:0] d;
    wire  [1:0] be;
    wire [31:0] q;
    reg         sent = 0;                                   // a read is under way
    reg         low;
    wire        req = m_req && !sent;
    wire        ack = sent ? valid : req && we && ready;
    wire [15:0] mem_q = low ? q[15:0] : q[31:16];
    always @(posedge sys) begin
        if (req && ready) low <= a[1];
        sent <= !reset && (sent ? !valid : req && ready && !we);
    end
    sdram #(.LATE(1)) ram (.clk(sys), .reset(reset), .req(req), .we(we), .addr(a[22:2]), .d({d, d}), .be(a[1] ? {2'b00, be} : {be, 2'b00}),
               .ready(ready), .valid(valid), .q(q), .cke(O_sdram_cke), .cs_n(O_sdram_cs_n), .ras_n(O_sdram_ras_n), .cas_n(O_sdram_cas_n),
               .wen_n(O_sdram_wen_n), .a(O_sdram_addr), .ba(O_sdram_ba), .dqm(O_sdram_dqm), .dq(IO_sdram_dq));

    wire        line_1, h40, v30, sample, menu;
    wire  [9:0] px_a;
    wire [10:0] px_q;
    wire signed [15:0] left, right;
    console all (.clk(sys), .reset(reset), .to_menu(s2 || !menu_n), .pin1(pad1), .pin2(pad2), .pad_th(pad_th), .mem_req(m_req), .mem_we(we), .mem_a(a), .mem_d(d), .mem_be(be), .mem_q(mem_q), .mem_ack(ack),
                 .rx(uart_rx), .tx(uart_tx), .sd_clk(sd_clk), .sd_cs(sd_cs), .sd_mosi(sd_mosi), .sd_miso(sd_miso),
                 .line_1(line_1), .h40(h40), .v30(v30), .px_clk(pix), .px_a(px_a), .px_q(px_q), .o_we(), .o_px(), .o_line(),
                 .sample(sample), .left(left), .right(right), .menu(menu));
    assign sd_1 = 1'b1, sd_2 = 1'b1;
    screen tv (.clk(clk), .sys(sys), .pix(pix), .hlock(hlock), .line_1(line_1), .h40(h40), .v30(v30), .px_a(px_a), .px_q(px_q),
               .sample(sample), .left(left), .right(right),
               .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n));

    reg [5:0] frames = 0;
    always @(posedge sys) if (line_1) frames <= frames + 1'b1;
    assign led = ~{lock, hlock, menu, frames[5:3]};
endmodule
