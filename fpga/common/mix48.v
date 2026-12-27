// FM and PSG together, and down to 48 kHz: 54 MHz / 1125 exactly. Each sample is the
// mean of all that passed in its time. The PSG only goes up from 0: what stands still
// is taken away slowly.
module mix48 (
    input                    clk,
    input                    reset,
    input signed      [16:0] fm_l, fm_r,
    input             [13:0] psg,
    output reg               tick = 0, // for a clock: new left and right from the next one on
    output reg signed [15:0] left = 0,
    output reg signed [15:0] right = 0
);
    reg         [10:0] n = 0;
    reg  signed [28:0] al = 0, ar = 0, hl = 0, hr = 0;
    wire signed [17:0] vl = fm_l + $signed({1'b0, psg}), vr = fm_r + $signed({1'b0, psg});
    wire               last = n == 1124;
    // the sum / 2250: >> 11, x 119305, >> 17
    reg                side = 0;
    reg  signed [17:0] x = 0;
    reg  signed [35:0] p = 0;
    wire signed [18:0] m = p >>> 17;
    reg  signed [27:0] dl = 0, dr = 0;                      // the mean of the last while, x 1024
    wire signed [27:0] dc = side ? dr : dl;
    wire signed [18:0] y  = m - (dc >>> 10);
    wire signed [15:0] cut = y > 32767 ? 16'h7fff : y < -32768 ? 16'h8000 : y[15:0];
    always @(posedge clk) begin
        n  <= last ? 11'd0 : n + 1'b1;
        al <= (n == 0 ? 29'sd0 : al) + vl;
        ar <= (n == 0 ? 29'sd0 : ar) + vr;
        if (n == 0) begin hl <= al; hr <= ar; end
        side <= n >= 6;
        x    <= side ? hr >>> 11 : hl >>> 11;
        p    <= x * 18'sd119305;
        if (n == 5)  begin left  <= cut; dl <= dl + y; end
        if (n == 12) begin right <= cut; dr <= dr + y; end
        tick <= n == 20;
        if (reset) {n, al, ar, hl, hr, dl, dr, left, right, tick} <= 0;
    end
endmodule
