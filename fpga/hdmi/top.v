// HDMI check for the Tang Nano 20K: picture and sound, see pattern.v. Starts
// with the Mega Drive's 860 x 524 (59.92 Hz); button S1 switches between that
// and the standard 858 x 525 (59.94 Hz). LED 0: 524 lines, LED 5: heartbeat.
module top (
    input        clk,
    input        s1,
    output [5:0] led,
    output       tmds_clk_p, tmds_clk_n,
    output [2:0] tmds_d_p, tmds_d_n
);
    wire       pix, locked, tick;
    wire [9:0] x, y, sym0, sym1, sym2;
    wire [7:0] r, g, b;
    wire [15:0] left, right;

    // A press is a change to high that lasts 20 ms
    reg [2:0]  s = 0;
    reg [19:0] still = 0;
    reg        down = 1, md = 1;
    reg [24:0] beat = 0;
    always @(posedge pix) begin
        beat  <= beat + 1'b1;
        s     <= {s[1:0], s1};
        still <= s[2] == down ? 20'd0 : still + 1'b1;
        if (&still) begin
            down <= s[2];
            if (s[2]) md <= !md;
        end
    end
    assign led = ~{beat[24], 4'b0000, md};

    pattern pat (.clk(pix), .x(x), .y(y), .md(md), .r(r), .g(g), .b(b),
                 .tick(tick), .left(left), .right(right));
    hdmi_tx tx (.clk(pix), .h_total(md ? 10'd860 : 10'd858), .v_total(md ? 10'd524 : 10'd525),
                .sync(1'b0), .sync_y(10'd0), .vic(md ? 7'd0 : 7'd2), .x(x), .y(y), .r(r), .g(g), .b(b),
                .audio_tick(tick), .audio_l(left), .audio_r(right),
                .sym0(sym0), .sym1(sym1), .sym2(sym2));
    hdmi_phy phy (.clk27(clk), .clk_pix(pix), .locked(locked), .sym0(sym0), .sym1(sym1), .sym2(sym2),
                  .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n));
endmodule
