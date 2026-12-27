// The 8 MB SDRAM inside the GW2AR-18: 2M words of 32 bits, 4 banks of 2048
// rows of 256. One word per access, every access 8 clocks (row opened, read or
// written, closed again), up to 108 MHz. CAS latency 2.
//
// req is taken in a clock where ready is high. For a read, valid follows, with
// the word in q. q samples the pins on every clock, so a test can also look at
// the clocks around valid. Which clock is right depends on the phase of the
// SDRAM's own clock: LATE = 1 moves valid one clock later.
module sdram #(
    parameter LATE    = 0,
    parameter REFRESH = 400,       // clocks between refreshes, 15.6 us at most
    parameter POWERUP = 32767      // clocks before the first command, 200 us
) (
    input             clk,
    input             reset,
    input             req,
    input             we,
    input      [20:0] addr,        // row 11, bank 2, column 8
    input      [31:0] d,
    input      [3:0]  be,
    output            ready,
    output reg        valid = 0,
    output reg [31:0] q,

    output            cke, cs_n,
    output reg        ras_n = 1,
    output reg        cas_n = 1,
    output reg        wen_n = 1,
    output reg [10:0] a,
    output reg [1:0]  ba,
    output reg [3:0]  dqm = 4'hf,
    inout      [31:0] dq
);
    localparam [2:0] NOP = 3'b111, ACT = 3'b011, RD = 3'b101, WR = 3'b100,
                     PRE = 3'b010, REF = 3'b001, MRS = 3'b000;
    localparam [1:0] IDLE = 0, ACCESS = 1, WAIT = 2;

    assign cke  = 1'b1;
    assign cs_n = 1'b0;

    reg [14:0] pwr = 0;
    reg [3:0]  init = 0;           // precharge, 8 refreshes, mode; 10 = done
    reg [1:0]  state = IDLE;
    reg [2:0]  t = 0;
    reg [9:0]  rcnt = 0;
    reg        rdue = 0;
    reg        we_r = 0;
    reg [7:0]  col;
    reg [31:0] d_r;
    reg [3:0]  be_r;
    reg [31:0] dq_out;
    reg        oe = 0;
    reg [3:0]  vpipe = 0;

    wire up = init == 10;
    assign ready = up && state == IDLE && !rdue;
    assign dq = oe ? dq_out : 32'bz;

    always @(posedge clk) begin
        q     <= dq;
        vpipe <= {vpipe[2:0], 1'b0};
        valid <= vpipe[LATE + 1];   // q then holds the pins 2 (or 3) clocks after RD
        {ras_n, cas_n, wen_n} <= NOP;
        oe    <= 0;
        dqm   <= 4'h0;
        t     <= t + 1'b1;

        if (rcnt == REFRESH - 1) begin
            rcnt <= 0;
            rdue <= 1;
        end else
            rcnt <= rcnt + 1'b1;

        case (state)
            IDLE: begin
                t <= 1;
                if (pwr != POWERUP)
                    pwr <= pwr + 1'b1;
                else if (!up) begin
                    init  <= init + 1'b1;
                    state <= WAIT;
                    ba    <= 0;
                    a     <= init == 0 ? 11'h400 : 11'h220;   // all banks : CL2, single words
                    {ras_n, cas_n, wen_n} <= init == 0 ? PRE : init == 9 ? MRS : REF;
                end else if (rdue) begin
                    rdue  <= 0;
                    state <= WAIT;
                    {ras_n, cas_n, wen_n} <= REF;
                end else if (req) begin
                    {ras_n, cas_n, wen_n} <= ACT;
                    {a, ba, col} <= addr;
                    we_r  <= we;
                    d_r   <= d;
                    be_r  <= be;
                    state <= ACCESS;
                end
            end
            ACCESS: begin
                if (t == 2) begin
                    {ras_n, cas_n, wen_n} <= we_r ? WR : RD;
                    a      <= {3'b100, col};                  // A10: close the row after
                    dqm    <= we_r ? ~be_r : 4'h0;
                    dq_out <= d_r;
                    oe     <= we_r;
                    vpipe[0] <= !we_r;
                end
                if (t == 7) state <= IDLE;
            end
            default: if (t == 7) state <= IDLE;
        endcase

        if (reset) begin
            pwr   <= 0;
            init  <= 0;
            state <= IDLE;
            rdue  <= 0;
            vpipe <= 0;
        end
    end
endmodule
