// mini.v on the Tang Nano 20K, over HDMI
module top (
    input        clk,                  // 27 MHz crystal
    output [5:0] led,
    output       uart_tx,
    output       tmds_clk_p, tmds_clk_n,
    output [2:0] tmds_d_p, tmds_d_n
);
    wire sys, lock, pix, hlock;
    rPLL #(.FCLKIN("27"), .DEVICE("GW2AR-18C"), .IDIV_SEL(0), .FBDIV_SEL(1), .ODIV_SEL(16)) pll (
        .CLKIN(clk), .CLKOUT(sys), .LOCK(lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(), .RESET(1'b0), .RESET_P(1'b0),
        .CLKFB(1'b0), .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0));
    reg [7:0] rcnt = 0;
    wire      reset = !rcnt[7];
    always @(posedge sys or negedge lock) if (!lock) rcnt <= 0; else if (reset) rcnt <= rcnt + 1'b1;

    wire        line_1, h40, v30;
    wire [9:0]  px_a;
    wire [10:0] px_q;
    wire [15:0] frames;
    wire        sample;
    wire signed [15:0] left, right;
    mini machine (.clk(sys), .reset(reset), .line_1(line_1), .h40(h40), .v30(v30), .px_clk(pix), .px_a(px_a), .px_q(px_q),
                  .frames(frames), .sample(sample), .left(left), .right(right), .tx(uart_tx));

    assign led = ~{lock, hlock, frames[7:4]};
    screen tv (.clk(clk), .sys(sys), .pix(pix), .hlock(hlock), .line_1(line_1), .h40(h40), .v30(v30), .px_a(px_a), .px_q(px_q),
               .sample(sample), .left(left), .right(right),
               .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n));
endmodule
