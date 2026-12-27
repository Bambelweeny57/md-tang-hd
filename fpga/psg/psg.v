// The SN76489 as in the VDP: three tones and noise. out is the sum of the levels,
// from 0 up; it can change every 240 clocks (16 of the Z80's).
module psg (
    input             clk,
    input             reset,
    input             we,              // for a clock
    input       [7:0] d,
    output reg [13:0] out = 0
);
    reg  [9:0]  tone  [0:3];
    reg  [3:0]  vol   [0:3];
    reg  [9:0]  count [0:3];
    reg  [3:0]  high = 0;
    reg  [2:0]  latch = 0, noise = 0;
    reg  [15:0] lfsr = 16'h8000;
    reg  [7:0]  div = 0;
    integer     i, k;
    initial for (k = 0; k < 4; k = k + 1) begin tone[k] = 0; vol[k] = 15; count[k] = 1; end

    wire [2:0]  to  = d[7] ? d[6:4] : latch;
    wire [9:0]  was = tone[to[2:1]];
    wire [1:0]  c   = div[1:0];                             // whose turn, in the first four clocks
    wire [9:0]  t   = c != 3 ? tone[c] : noise[1:0] == 3 ? tone[2] : 10'd16 << noise[1:0];
    wire        end_ = count[c] <= 1;
    always @(posedge clk) begin
        div <= div == 239 ? 8'd0 : div + 1'b1;
        if (div < 4) begin
            count[c] <= !end_ ? count[c] - 1'b1 : t == 0 ? 10'd1 : t;
            if (end_) begin
                high <= high ^ (4'd1 << c);
                if (c == 3 && !high[3]) lfsr <= {noise[2] ? lfsr[0] ^ lfsr[3] : lfsr[0], lfsr[15:1]};
            end
        end
        if (we) begin
            latch <= to;
            if (to[0]) vol[to[2:1]] <= d[3:0];
            else if (to[2:1] == 3) begin
                noise <= d[2:0];
                lfsr  <= 16'h8000;
            end else tone[to[2:1]] <= d[7] ? {was[9:4], d[3:0]} : {d[5:0], was[3:0]};
        end
        if (reset) begin
            {div, high, latch, noise} <= 0;
            lfsr <= 16'h8000;
            for (i = 0; i < 4; i = i + 1) begin tone[i] <= 0; vol[i] <= 15; count[i] <= 1; end
        end
    end

    // the sum, one after the other
    reg  [11:0] level;                                      // 2 dB a step
    reg  [1:0]  s = 0;
    reg  [13:0] sum = 0;
    wire        on = s == 3 ? lfsr[0] : high[s];
    always @* case (vol[s])
        0: level = 2800;  1: level = 2224;  2: level = 1767;  3: level = 1403;
        4: level = 1115;  5: level = 886;   6: level = 703;   7: level = 559;
        8: level = 444;   9: level = 353;   10: level = 280;  11: level = 222;
        12: level = 177;  13: level = 140;  14: level = 111;  15: level = 0;
    endcase
    always @(posedge clk) begin
        s   <= s + 1'b1;
        sum <= (s == 0 ? 14'd0 : sum) + (on ? level : 12'd0);
        if (s == 0) out <= sum;
        if (reset) {s, sum, out} <= 0;
    end
endmodule
