// The Mega Drive on the Tang Nano 20K: machine.v, its memory in the SDRAM, picture and sound over HDMI.
// Until the SD card is in, games come from the PC over serial, and so do the buttons: tools/play.py
module top (
    input        clk,                  // 27 MHz crystal
    output [5:0] led,
    input        uart_rx,
    output       uart_tx,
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

    // ---- memory: the loader's while the machine stands still ----
    wire        stop;
    wire        m_req, m_we, l_req, l_we;
    wire [22:1] m_a, l_a;
    wire [15:0] m_d, l_d;
    wire  [1:0] m_be;
    wire        ready, valid;
    wire [31:0] q;
    reg         sent = 0;                                   // a read is under way
    reg         low;
    wire        req = (stop ? l_req : m_req) && !sent;
    wire        we  = stop ? l_we : m_we;
    wire [22:1] a   = stop ? l_a : m_a;
    wire [15:0] d   = stop ? l_d : m_d;
    wire  [1:0] be  = stop ? 2'b11 : m_be;
    wire        ack = sent ? valid : req && we && ready;
    wire [15:0] mem_q = low ? q[15:0] : q[31:16];
    always @(posedge sys) begin
        if (req && ready) low <= a[1];
        sent <= !reset && (sent ? !valid : req && ready && !we);
    end
    sdram #(.LATE(1)) ram (.clk(sys), .reset(reset), .req(req), .we(we), .addr(a[22:2]), .d({d, d}), .be(a[1] ? {2'b00, be} : {be, 2'b00}),
               .ready(ready), .valid(valid), .q(q), .cke(O_sdram_cke), .cs_n(O_sdram_cs_n), .ras_n(O_sdram_ras_n), .cas_n(O_sdram_cas_n),
               .wen_n(O_sdram_wen_n), .a(O_sdram_addr), .ba(O_sdram_ba), .dqm(O_sdram_dqm), .dq(IO_sdram_dq));

    wire [87:0] cart;                                       // {pal, abroad, big, sram, sram_first, ee, 2 spare, sram_from, sram_to, ee_wires}
    wire [15:0] pads;                                       // each SACBRLDU, high when down
    loader pc (.clk(sys), .reset(reset), .rx(uart_rx), .tx(uart_tx), .stop(stop), .cart(cart), .pads(pads), .mem_req(l_req), .mem_we(l_we),
               .mem_a(l_a), .mem_d(l_d), .mem_q(mem_q), .mem_ack(stop && ack));

    // ---- the machine. The FM wants a while in reset ----
    reg  [7:0] off = 0;
    always @(posedge sys) if (reset || stop) off <= 0; else if (!off[7]) off <= off + 1'b1;
    function [6:0] pad(input [7:0] p, input th);            // one with three buttons
        pad = th ? {1'b1, ~p[5:0]} : {1'b0, ~p[7:6], 2'b00, ~p[1:0]};
    endfunction
    wire  [1:0] th;
    wire        line_1, h40, v30, sample;
    wire  [9:0] px_a;
    wire [10:0] px_q;
    wire signed [15:0] left, right;
    machine md (.clk(sys), .reset(!off[7]), .pal(cart[87]), .abroad(cart[86]), .big(cart[85]), .sram(cart[84]), .sram_first(cart[83]),
                .ee(cart[82]), .sram_from(cart[79:57]), .sram_to(cart[55:33]), .ee_wires(cart[31:0]),
                .mem_req(m_req), .mem_we(m_we), .mem_a(m_a), .mem_d(m_d), .mem_be(m_be), .mem_q(mem_q), .mem_ack(!stop && ack),
                .pad1(pad(pads[15:8], th[0])), .pad2(pad(pads[7:0], th[1])), .pad_th(th),
                .line_1(line_1), .h40(h40), .v30(v30), .px_clk(pix), .px_a(px_a), .px_q(px_q), .o_we(), .o_px(), .o_line(),
                .sample(sample), .left(left), .right(right));
    screen tv (.clk(clk), .sys(sys), .pix(pix), .hlock(hlock), .line_1(line_1), .h40(h40), .v30(v30), .px_a(px_a), .px_q(px_q),
               .sample(sample), .left(left), .right(right),
               .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n));

    reg [5:0] frames = 0;
    always @(posedge sys) if (line_1) frames <= frames + 1'b1;
    assign led = ~{lock, hlock, !stop, frames[5:3]};
endmodule
