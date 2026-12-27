// Tests all of the SDRAM at each of the 16 phases of its clock. Per phase:
// every word written with a pattern made from its address, then some bytes of
// each inverted (byte enables), then everything read back. Each read is judged
// on two clocks, early and late. Reports a line per phase over serial:
//   P5 E00000000 L001FFFFF     phase, wrong words early, wrong words late (hex)
// and "END" after a sweep, then starts again. With FIXED = 0 to 15 it stays at that
// phase, and P is only the number of the pass.
module sdram_test #(
    parameter AW      = 21,        // fewer address bits for simulation
    parameter DIV     = 938,
    parameter POWERUP = 32767,
    parameter FIXED   = -1,
    parameter SETTLE  = 20         // log2 of the clocks to wait after a phase change
) (
    input             clk,
    output     [3:0]  phase,
    output            tx,
    output            cke, cs_n, ras_n, cas_n, wen_n,
    output     [10:0] a,
    output     [1:0]  ba,
    output     [3:0]  dqm,
    inout      [31:0] dq
);
    localparam [2:0] SETTLING = 0, FILL = 1, PART = 2, READ = 3, DRAIN = 4, REPORT = 5;

    reg [3:0]      pass = 0;
    assign phase = FIXED < 0 ? pass : FIXED;

    reg [2:0]      state = SETTLING;
    reg [SETTLE:0] wait_cnt = 0;
    reg [AW-1:0]   n = 0;
    reg [31:0]     err_e = 0, err_l = 0;

    // Spread the short address of a simulation over rows, banks and columns
    wire [20:0] addr;
    generate
        if (AW == 21) assign addr = n;
        else          assign addr = {n[AW-1:5], {(21-AW){n[AW-1]}}, n[4:0]};
    endgenerate

    function [31:0] pattern(input [20:0] x);
        pattern = {x[10:0], x} ^ {32{x[0] ^ x[8]}};
    endfunction
    function [3:0] some(input [20:0] x);
        some = x[3:0] ^ x[7:4] ^ x[14:11];
    endfunction
    function [31:0] result(input [20:0] x);
        reg [3:0] inv;
        begin
            inv = some(x);
            result = pattern(x) ^ {{8{inv[3]}}, {8{inv[2]}}, {8{inv[1]}}, {8{inv[0]}}};
        end
    endfunction

    wire ready, valid;
    wire [31:0] q;
    wire req = state == FILL || state == PART || state == READ;
    sdram #(.POWERUP(POWERUP)) ram (
        .clk(clk), .reset(state == SETTLING),
        .req(req), .we(state != READ), .addr(addr),
        .d(state == PART ? ~pattern(addr) : pattern(addr)),
        .be(state == PART ? some(addr) : 4'hf),
        .ready(ready), .valid(valid), .q(q),
        .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .wen_n(wen_n),
        .a(a), .ba(ba), .dqm(dqm), .dq(dq)
    );

    // Compare over a few clocks; the expected word waits from the request on
    reg [31:0] want;
    reg [31:0] q_d, diff_e, diff_l;
    reg        v1 = 0, v2 = 0, v3 = 0, bad_e = 0, bad_l = 0;
    always @(posedge clk) begin
        if (state == READ && ready) want <= result(addr);
        v1 <= valid;
        v2 <= v1;
        v3 <= v2;
        q_d    <= q;
        diff_e <= q_d ^ want;    // with v1: q_d is the word at valid
        diff_l <= q ^ want;      //          q the one a clock later
        bad_e  <= |diff_e;
        bad_l  <= |diff_l;
        if (state == SETTLING) begin
            err_e <= 0;
            err_l <= 0;
        end else if (v3) begin
            err_e <= err_e + bad_e;
            err_l <= err_l + bad_l;
        end
    end

    // Report
    function [7:0] hex(input [3:0] x);
        hex = x < 10 ? 8'h30 + x : 8'h37 + x;
    endfunction
    reg  [4:0] pos = 0;
    reg  [7:0] ch;
    wire [4:0] last = pass == 15 ? 28 : 23;
    always @* begin
        ch = " ";
        if (pos == 0)                    ch = "P";
        else if (pos == 1)               ch = hex(pass);
        else if (pos == 3)               ch = "E";
        else if (pos >= 4 && pos <= 11)  ch = hex(err_e >> (4 * (11 - pos)));
        else if (pos == 13)              ch = "L";
        else if (pos >= 14 && pos <= 21) ch = hex(err_l >> (4 * (21 - pos)));
        else if (pos == 22 || pos == 27) ch = 8'h0d;
        else if (pos == 23 || pos == 28) ch = 8'h0a;
        else if (pos == 24)              ch = "E";
        else if (pos == 25)              ch = "N";
        else if (pos == 26)              ch = "D";
    end
    reg  [7:0] ch_r;
    reg  [1:0] gap = 0;            // lets ch settle into ch_r
    wire busy;
    wire send = state == REPORT && gap == 3 && !busy;
    uart_tx #(.DIV(DIV)) uart (.clk(clk), .data(ch_r), .send(send), .busy(busy), .tx(tx));

    always @(posedge clk) begin
        ch_r <= ch;
        gap  <= state != REPORT || send ? 0 : gap == 3 ? 3 : gap + 1'b1;
        case (state)
            SETTLING: begin
                n        <= 0;
                wait_cnt <= wait_cnt + 1'b1;
                if (wait_cnt[SETTLE]) state <= FILL;
            end
            FILL, PART, READ:
                if (ready) begin
                    n <= n + 1'b1;
                    if (&n) state <= state + 1'b1;
                end
            DRAIN: begin
                wait_cnt <= n == 0 ? 0 : wait_cnt;
                n <= n + 1'b1;
                pos <= 0;
                if (n[4:0] == 31) state <= REPORT;
            end
            default: if (send) begin
                pos <= pos + 1'b1;
                if (pos == last) begin
                    pass  <= pass + 1'b1;
                    state <= SETTLING;
                end
            end
        endcase
    end
endmodule
