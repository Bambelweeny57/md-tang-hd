// Writes the symbols, and what went in, for decode.py. +md=1: 860 x 524.
// Starts two lines before the end of an 860 x 524 frame, so that the change of
// mode is in it, then writes one whole frame and the first 3 lines of the next.
module tb;
    reg clk = 0; always #1 clk = ~clk;
    integer md = 1, f, n = 0, total;
    localparam SKIP = 2 * 860;
    wire [9:0] x, y, s0, s1, s2; wire [7:0] r, g, b; wire tick; wire [15:0] l, rr;
    pattern pat (.clk(clk), .x(x), .y(y), .md(md[0]), .r(r), .g(g), .b(b), .tick(tick), .left(l), .right(rr));
    hdmi_tx tx (.clk(clk), .h_total(md ? 10'd860 : 10'd858), .v_total(md ? 10'd524 : 10'd525), .sync(1'b0), .sync_y(10'd0), .vic(md ? 7'd0 : 7'd2),
        .x(x), .y(y), .r(r), .g(g), .b(b), .audio_tick(tick), .audio_l(l), .audio_r(rr), .sym0(s0), .sym1(s1), .sym2(s2));
    reg [1023:0] name;
    initial begin
        if ($value$plusargs("md=%d", md)); if ($value$plusargs("out=%s", name));
        f = $fopen(name, "w");
        total = SKIP + (md ? 860 * 527 : 858 * 528);
        tx.y = 522;
    end
    always @(negedge clk) begin
        if (tick) $fwrite(f, "A%04x%04x\n", l, rr);
        if (n >= SKIP) $fwrite(f, "%03x%03x%03x%02x%02x%02x\n", s0, s1, s2, r, g, b);
        n = n + 1;
        if (n == total) $finish;
    end
endmodule
