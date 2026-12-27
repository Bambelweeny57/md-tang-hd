// mini.v on the Tang Nano 20K, its picture twice its size over HDMI. The two
// clocks come from the one crystal, so 2 lines of HDMI (860 pixels at 27 MHz)
// last exactly one of the VDP (3440 clocks at 54 MHz): no frame buffer.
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
    wire signed [16:0] left, right;
    mini machine (.clk(sys), .reset(reset), .line_1(line_1), .h40(h40), .v30(v30), .px_clk(pix), .px_a(px_a), .px_q(px_q),
                  .frames(frames), .sample(sample), .left(left), .right(right), .tx(uart_tx));

    // To 48 kHz by taking the last sample: a filter comes later. It stands still for 1008 clocks, so
    // it is safe to take a few clocks after news of it has come across
    reg        news = 0;
    reg  [2:0] news_d = 0;
    reg [15:0] al = 0, ar = 0;
    always @(posedge sys) if (sample) news <= !news;
    always @(posedge pix) begin
        news_d <= {news_d[1:0], news};
        if (news_d[2] != news_d[1]) begin al <= left[16:1]; ar <= right[16:1]; end
    end
    assign led = ~{lock, hlock, frames[7:4]};

    // Line 0 is wanted from clock 400 of line 1 on: well after it was drawn, and
    // its second showing is over well before its place is used again
    reg [8:0] wait_ = 0;
    reg       sync = 0;
    always @(posedge sys) begin
        if (line_1) wait_ <= 1;
        else if (wait_ != 0) wait_ <= wait_ == 400 ? 9'd0 : wait_ + 1'b1;
        if (wait_ == 400) sync <= !sync;
    end

    wire [9:0] x, y, sym0, sym1, sym2;
    wire [9:0] top_y = v30 ? 10'd0 : 10'd16;
    wire       in_y  = y >= top_y && y < 10'd480 - top_y;
    wire [9:0] my    = y - top_y;
    // 640 of the 720 pixels: each one twice, or in the 256 wide mode twice and three times by turns
    reg  [8:0] mx = 0;
    reg  [2:0] part = 0;
    reg        in_1 = 0, in_2 = 0;
    wire       in_x = x >= 40 && x < 680;
    wire [2:0] part_n = part + 3'd2;
    always @(posedge pix) begin
        if (!in_x) begin mx <= 0; part <= 0; end
        else if (h40) begin
            part[0] <= !part[0];
            if (part[0]) mx <= mx + 1'b1;
        end else if (part_n >= 5) begin
            part <= part_n - 3'd5;
            mx   <= mx + 1'b1;
        end else part <= part_n;
        in_1 <= in_x && in_y;
        in_2 <= in_1;
    end
    assign px_a = {my[1], mx};

    // The chip's DAC in 15 steps: shadow uses the lower 8, highlight the upper ones
    function [7:0] dac(input [2:0] v, input [1:0] light);
        case (light == 0 ? {1'b0, v} : light == 1 ? {v, 1'b0} : {1'b0, v} + 4'd7)
            0: dac = 0;      1: dac = 29;     2: dac = 52;     3: dac = 70;     4: dac = 87;
            5: dac = 101;    6: dac = 116;    7: dac = 130;    8: dac = 144;    9: dac = 158;
            10: dac = 172;   11: dac = 187;   12: dac = 206;   13: dac = 228;   default: dac = 255;
        endcase
    endfunction
    // hdmi_tx wants the colour one clock after x. It is there two later, and the picture
    // two pixels further right: nobody will know
    reg [7:0] cr, cg, cb;
    always @(posedge pix) begin
        cr <= in_1 ? dac(px_q[2:0], px_q[10:9]) : 8'd0;
        cg <= in_1 ? dac(px_q[5:3], px_q[10:9]) : 8'd0;
        cb <= in_1 ? dac(px_q[8:6], px_q[10:9]) : 8'd0;
    end
    hdmi_tx tx (.clk(pix), .h_total(10'd860), .v_total(10'd524), .sync(sync), .sync_y(top_y), .vic(7'd0), .x(x), .y(y),
                .r(cr), .g(cg), .b(cb), .audio_tick(), .audio_l(al), .audio_r(ar), .sym0(sym0), .sym1(sym1), .sym2(sym2));
    hdmi_phy phy (.clk27(clk), .clk_pix(pix), .locked(hlock), .sym0(sym0), .sym1(sym1), .sym2(sym2),
                  .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n));
endmodule
